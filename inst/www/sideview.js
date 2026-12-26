/**
 * sideview.js - Core frontend engine for Sideview 2D Infinite Canvas
 * Manages panzoom, draggable table cards, snap-to-edge docking, synchronized scrolling,
 * cell highlighting, SVG bezier field connections, inline renaming, and Shiny messaging.
 */

(function (global) {
  'use strict';

  // Helper to safely dispatch Shiny input values
function sendToShiny(name, value) {
    if (typeof global.Shiny !== 'undefined' && typeof global.Shiny.setInputValue === 'function') {
      global.Shiny.setInputValue(name, value, { priority: 'event' });
      return true;
    } else {
      // Standalone mode / browser console fallback
      if (typeof console !== 'undefined' && console.debug) {
        console.debug('[Sideview Event]', name, value);
      }
      return false;
    }
  }

  // Module-level cached Intl.Collator for high-performance 100k+ row string sorting
  var _sideviewCollator = (typeof Intl !== 'undefined' && Intl.Collator)
    ? new Intl.Collator(undefined, { numeric: true, sensitivity: 'base' })
    : null;

  /**
   * VirtualTable - High-performance virtualized table renderer for 100k+ rows
   * Maintains accurate scrollbars via top/bottom spacers while rendering only visible rows + buffer.
   */
  function VirtualTable(tableOrContainer, options) {
    var self = this;
    options = options || {};

    if (typeof tableOrContainer === 'string') {
      tableOrContainer = document.querySelector(tableOrContainer);
    }
    if (!tableOrContainer) {
      throw new Error('VirtualTable target element not found');
    }

    if (tableOrContainer.tagName === 'TABLE') {
      this.table = tableOrContainer;
      this.scrollContainer = tableOrContainer.closest('.sideview-card-body') ||
                             tableOrContainer.closest('.sideview-table-viewport') ||
                             tableOrContainer.parentElement;
    } else {
      this.scrollContainer = tableOrContainer;
      this.table = tableOrContainer.querySelector('table') || tableOrContainer;
    }

    if (this.scrollContainer && !this.scrollContainer.classList.contains('sideview-table-viewport')) {
      this.scrollContainer.classList.add('sideview-table-viewport');
    }
    if (this.table && !this.table.classList.contains('sideview-table-virtual')) {
      this.table.classList.add('sideview-table-virtual');
    }

    this.options = Object.assign({
      rowHeight: 28,
      buffer: 10,
      colNames: null,
      colTypes: {},
      data: null
    }, options);

    this.rowHeight = this.options.rowHeight || 28;
    this.buffer = this.options.buffer !== undefined ? this.options.buffer : 10;
    this.colNames = this.options.colNames ? this.options.colNames.slice() : [];
    this.colTypes = this.options.colTypes || {};
    // columns R treats as numbers although their class name (in colTypes) does not say so
    this.numericCols = this.options.numericCols || [];
    this.data = this.options.data || null;
    // by source column name, the rows whose value R's is.na() counts as missing (SPSS declared missing)
    this.declaredNa = Object.create(null);
    var declared = this.options.declaredNa || {};
    for (var dn in declared) {
      var marked = this.declaredNa[dn] = Object.create(null);
      asArray(declared[dn]).forEach(function (row) { marked[row] = true; });
    }

    this.totalRows = 0;
    this.highlightedColumns = new Map();
    this.highlightedCells = new Map();
    this.filteredIndices = null;
    this.sortState = { colName: null, colIndex: -1, direction: 'none' };
    this.activeSortIndices = null;
    this.currentFilter = null;
    this._ticking = false;

    this.initDOM();
    this.initData();
    this.attachScrollListener();
    this.render();

    this.table._virtualTable = this;
    if (this.scrollContainer) {
      this.scrollContainer._virtualTable = this;
    }
  }

  // A screen-reader-only <caption> with the card name (a text node, so no escaping is needed).
  function ensureTableCaption(table, name) {
    var cap = table.querySelector(':scope > caption');
    if (!cap) {
      cap = document.createElement('caption');
      table.insertBefore(cap, table.firstChild);
    }
    cap.className = 'sv-sr-only';
    cap.textContent = String(name);
  }

  VirtualTable.prototype.initDOM = function () {
    this.tbody = this.table.querySelector('tbody');
    if (!this.tbody) {
      this.tbody = document.createElement('tbody');
      this.table.appendChild(this.tbody);
    }

    this.topSpacer = document.createElement('tr');
    this.topSpacer.className = 'sideview-virtual-spacer sideview-virtual-spacer-top';
    this.topCell = document.createElement('td');
    this.topSpacer.appendChild(this.topCell);

    this.bottomSpacer = document.createElement('tr');
    this.bottomSpacer.className = 'sideview-virtual-spacer sideview-virtual-spacer-bottom';
    this.bottomCell = document.createElement('td');
    this.bottomSpacer.appendChild(this.bottomCell);
  };

  VirtualTable.prototype.initData = function () {
    var self = this;
    if (this.data) {
      if (!Array.isArray(this.data) && typeof this.data === 'object') {
        if (!this.colNames.length) {
          this.colNames = Object.keys(this.data);
        }
        if (this.colNames.length > 0 && Array.isArray(this.data[this.colNames[0]])) {
          this.totalRows = this.data[this.colNames[0]].length;
        } else {
          this.totalRows = 0;
        }
      } else if (Array.isArray(this.data)) {
        this.totalRows = this.data.length;
        if (!this.colNames.length && this.totalRows > 0) {
          var firstRow = this.data[0];
          if (!Array.isArray(firstRow) && typeof firstRow === 'object') {
            this.colNames = Object.keys(firstRow);
          }
        }
      }
      this.tbody.innerHTML = '';
      this.tbody.appendChild(this.topSpacer);
      this.tbody.appendChild(this.bottomSpacer);
    } else {
      var existingRows = Array.from(this.tbody.querySelectorAll('tr:not(.sideview-virtual-spacer)'));
      if (existingRows.length > 0) {
        if (!this.colNames.length) {
          var ths = this.table.querySelectorAll('thead th');
          ths.forEach(function (th) {
            self.colNames.push(th.dataset.colName || th.textContent.trim());
          });
        }
        var extracted = {};
        this.colNames.forEach(function (cn) { extracted[cn] = []; });
        existingRows.forEach(function (tr) {
          self.colNames.forEach(function (cn, colIdx) {
            var cell = tr.cells[colIdx];
            if (cell && cell.hasAttribute && cell.hasAttribute('data-declared-na')) {
              (self.declaredNa[cn] || (self.declaredNa[cn] = Object.create(null)))[extracted[cn].length] = true;
            }
            extracted[cn].push(domCellValue(cell));
          });
        });
        this.data = extracted;
        this.totalRows = existingRows.length;

        this.tbody.innerHTML = '';
        this.tbody.appendChild(this.topSpacer);
        this.tbody.appendChild(this.bottomSpacer);
      } else {
        this.tbody.appendChild(this.topSpacer);
        this.tbody.appendChild(this.bottomSpacer);
      }
    }

    var numCols = this.colNames.length || this.table.querySelectorAll('thead th').length || 1;
    this.topCell.colSpan = numCols;
    this.bottomCell.colSpan = numCols;

    // Column types rendered by the server (data-col-type) keep numbers right-aligned
    // without re-parsing cell text.
    var typeHeaders = this.table.querySelectorAll('thead th');
    for (var t = 0; t < typeHeaders.length; t++) {
      var thType = typeHeaders[t].dataset ? typeHeaders[t].dataset.colType : null;
      var thName = this.colNames[t];
      if (thType && thName && !this.colTypes[thName]) this.colTypes[thName] = thType;
    }
    // Names as the R session knows them; UI renames don't change the source data.
    this.sourceColNames = this.colNames.slice();
  };

  VirtualTable.prototype.sourceColName = function (colName) {
    var pos = this.colNames.indexOf(colName);
    return pos >= 0 && this.sourceColNames[pos] !== undefined ? this.sourceColNames[pos] : colName;
  };

  // A column's values with the declared-missing ones as null, for whatever goes by R's is.na().
  VirtualTable.prototype.asMissing = function (colName, values) {
    var rows = this.declaredNa[this.sourceColName(colName)];
    return rows ? values.map(function (v, i) { return rows[i] ? null : v; }) : values;
  };

  // The type a filter goes by: "numeric" for a column R calls numeric, else its class name.
  VirtualTable.prototype.filterType = function (colName) {
    if (this.numericCols.indexOf(this.sourceColName(colName)) >= 0) return 'numeric';
    return this.colTypes[colName] || '';
  };

  VirtualTable.prototype.attachScrollListener = function () {
    var self = this;
    if (!this.scrollContainer) return;
    this._scrollHandler = function () {
      if (self._ticking) return;
      self._ticking = true;
      requestAnimationFrame(function () {
        self._ticking = false;
        self.render();
      });
    };
    this.scrollContainer.addEventListener('scroll', this._scrollHandler, { passive: true });
  };

  VirtualTable.prototype.getActiveIndices = function () {
    if (this.filteredIndices !== null) {
      return this.filteredIndices;
    }
    if (this.activeSortIndices !== null) {
      return this.activeSortIndices;
    }
    return null;
  };

  VirtualTable.prototype.getRowCount = function () {
    if (this.remote && this.remote.active) return this.remote.count;
    var active = this.getActiveIndices();
    return active !== null ? active.length : this.totalRows;
  };

  VirtualTable.prototype.getCellValue = function (rowIndex, colName, colIndex) {
    if (!this.data) return '';
    if (this.data[colName] !== undefined) {
      return this.data[colName][rowIndex];
    }
    if (Array.isArray(this.data) && this.data[rowIndex] !== undefined) {
      var row = this.data[rowIndex];
      if (Array.isArray(row)) return row[colIndex];
      if (row && typeof row === 'object') return row[colName];
    }
    return '';
  };

  function compareCellText(a, b) {
    return _sideviewCollator
      ? _sideviewCollator.compare(a, b)
      : a.localeCompare(b, undefined, { numeric: true, sensitivity: 'base' });
  }

  // What a cell shows for a value: "NA" for a missing one. The card render and cellText share it.
  function cellDisplay(val) {
    if (val === null || val === undefined) return 'NA';
    return typeof val === 'number' ? global.SideviewPipeline.numText(val) : val;
  }

  // The value of a server-rendered cell (see sv_rows_html()).
  function domCellValue(cell) {
    if (!cell) return '';
    return global.SideviewPipeline.cellValue(cell.textContent,
      !!(cell.classList && cell.classList.contains('is-number')),
      !!(cell.hasAttribute && cell.hasAttribute('data-na')));
  }

  /**
   * The text the card cell at virtual row i (sorted, filtered order) and column col (a name or a
   * position) shows: "NA" when missing. null while the row's block has not landed yet (the request
   * is made; onBlock tells when it is in), or when i is outside the table.
   */
  VirtualTable.prototype.cellText = function (i, col) {
    var c = typeof col === 'number' ? col : this.colNames.indexOf(col);
    if (c < 0 || c >= this.colNames.length || i < 0 || i >= this.getRowCount()) return null;
    var val;
    if (this.remote && this.remote.active) {
      var row = this.remoteRowAt(i);
      if (!row) return null;
      val = row.get(c);
    } else {
      var active = this.getActiveIndices();
      val = this.getCellValue(active !== null ? active[i] : i, this.colNames[c], c);
    }
    return String(cellDisplay(val));
  };

  /** Call fn(blockIndex) after a remote row block lands; returns the function that unsubscribes. */
  VirtualTable.prototype.onBlock = function (fn) {
    var self = this;
    if (!this._blockListeners) this._blockListeners = [];
    this._blockListeners.push(fn);
    return function () {
      var k = self._blockListeners ? self._blockListeners.indexOf(fn) : -1;
      if (k >= 0) self._blockListeners.splice(k, 1);
    };
  };

  // Row height in px (the CSS row height must match); re-renders the rendered window.
  VirtualTable.prototype.setRowHeight = function (px) {
    px = Number(px);
    if (!(px > 0) || px === this.rowHeight) return;
    // Keep the first visible row: rescale the scroll position by the new row height.
    var sc = this.scrollContainer;
    var firstRow = sc ? sc.scrollTop / this.rowHeight : 0;
    this.rowHeight = px;
    this.render();
    if (sc && firstRow > 0) {
      // after the render, so the spacers already have the new total height
      sc.scrollTop = firstRow * px;
      this.render();
    }
  };

  VirtualTable.prototype.render = function () {
    var totalCount = this.getRowCount();
    // Table ARIA: the rendered window is a slice, so say how big the whole table is. Header = row 1.
    var numColsAria = this.colNames.length || this.table.querySelectorAll('thead th').length || 1;
    if (isFinite(totalCount)) this.table.setAttribute('aria-rowcount', String(totalCount + 1));
    else this.table.removeAttribute('aria-rowcount');
    this.table.setAttribute('aria-colcount', String(numColsAria));
    var headTr = this.table.querySelector('thead tr');
    if (headTr) headTr.setAttribute('aria-rowindex', '1');
    var totalVirtualHeight = totalCount * this.rowHeight;
    var scrollTop = this.scrollContainer ? this.scrollContainer.scrollTop : 0;
    var viewportHeight = this.scrollContainer ? (this.scrollContainer.clientHeight || 380) : 380;

    var visibleStart = Math.floor(scrollTop / this.rowHeight);
    var visibleCount = Math.ceil(viewportHeight / this.rowHeight);

    var startIndex = Math.max(0, visibleStart - this.buffer);
    var endIndex = Math.min(totalCount, visibleStart + visibleCount + this.buffer);

    var topHeight = startIndex * this.rowHeight;
    var bottomHeight = Math.max(0, (totalCount - endIndex) * this.rowHeight);

    this.topSpacer.style.height = topHeight + 'px';
    this.topCell.style.height = topHeight + 'px';
    this.topSpacer.style.display = topHeight > 0 ? '' : 'none';

    this.bottomSpacer.style.height = bottomHeight + 'px';
    this.bottomCell.style.height = bottomHeight + 'px';
    this.bottomSpacer.style.display = bottomHeight > 0 ? '' : 'none';

    var numCols = this.colNames.length || this.table.querySelectorAll('thead th').length || 1;
    this.topCell.colSpan = numCols;
    this.bottomCell.colSpan = numCols;

    var active = this.getActiveIndices();
    var remoteOn = !!(this.remote && this.remote.active);
    var frag = document.createDocumentFragment();

    for (var i = startIndex; i < endIndex; i++) {
      var remoteRow = remoteOn ? this.remoteRowAt(i) : null;
      var rawRowIndex = remoteOn ? (remoteRow ? remoteRow.id : -1) : (active !== null ? active[i] : i);
      var tr = document.createElement('tr');
      tr.dataset.rowIndex = rawRowIndex;
      tr.dataset.virtualIndex = i;
      tr.setAttribute('aria-rowindex', String(i + 2));
      if (remoteOn && !remoteRow) tr.className = 'sideview-row-loading';

      for (var c = 0; c < numCols; c++) {
        var colName = this.colNames[c];
        var td = document.createElement('td');
        var val = remoteOn
          ? (remoteRow ? remoteRow.get(c) : '…')
          : this.getCellValue(rawRowIndex, colName, c);
        td.textContent = cellDisplay(val);

        var knownType = this.colTypes ? this.colTypes[colName] : null;
        var isNum = (knownType === 'numeric' || knownType === 'integer' || knownType === 'double') ||
                    (typeof val === 'number') ||
                    (!knownType && !isNaN(parseFloat(val)) && isFinite(val) && val !== '' && val !== 'NA');
        if (isNum) {
          td.classList.add('is-number');
        }

        // Apply column highlight
        if (this.highlightedColumns.has(colName)) {
          var hColColor = this.highlightedColumns.get(colName);
          if (hColColor && hColColor !== 'clear') {
            td.classList.add('sv-highlight-' + hColColor, 'sideview-cell-highlight');
          }
        }

        // Apply cell highlight
        var cellKey = rawRowIndex + '_' + c;
        if (this.highlightedCells.has(cellKey)) {
          var hCellColor = this.highlightedCells.get(cellKey);
          if (hCellColor && hCellColor !== 'clear') {
            td.classList.add('sv-highlight-' + hCellColor, 'sideview-cell-highlight');
          }
        }

        tr.appendChild(td);
      }
      frag.appendChild(tr);
    }

    while (this.topSpacer.nextSibling && this.topSpacer.nextSibling !== this.bottomSpacer) {
      this.tbody.removeChild(this.topSpacer.nextSibling);
    }
    this.tbody.insertBefore(frag, this.bottomSpacer);
  };

  VirtualTable.prototype.sort = function (colIndex, colName, direction) {
    this.sortState = { colIndex: colIndex, colName: colName, direction: direction };
    if (!colName && this.colNames[colIndex]) {
      colName = this.colNames[colIndex];
    }
    // A new ordering starts from the first row, as filtering does.
    if (this.scrollContainer) this.scrollContainer.scrollTop = 0;
    if (this.remote) {
      this.remote.spec.sort = direction === 'none' ? null : { col: this.sourceColName(colName), dir: direction };
      this.resetRemote();
      return;
    }

    if (direction === 'none') {
      this.activeSortIndices = null;
      if (this.currentFilter) {
        this.reapplyFilter();
      }
    } else {
      var values = [];
      for (var i = 0; i < this.totalRows; i++) values.push(this.getCellValue(i, colName, colIndex));
      var indices = global.SideviewPipeline.sortRows(values, direction, compareCellText);

      this.activeSortIndices = indices;
      if (this.currentFilter) {
        this.reapplyFilter();
      }
    }

    this.render();
  };

  // The row-filter presets of a card's menu and the list view: table operators, no column.
  var ROW_FILTERS = [['any_na', 'Rows with any missing value'], ['complete', 'Complete cases only']];

  // The optional fields of an "is missing" / "is not missing" filter; `from` may carry any of them.
  function missingOptions(into, from) {
    ['blank', 'inf', 'sentinels'].forEach(function (k) {
      if (from && from[k]) into[k] = from[k];
    });
    return into;
  }

  VirtualTable.prototype.filter = function (colIndex, colName, operator, value, opts) {
    if (!colName && this.colNames[colIndex]) {
      colName = this.colNames[colIndex];
    }
    this.currentFilter = missingOptions(
      { colIndex: colIndex, colName: colName, operator: operator, value: value }, opts);
    // a table filter (row-filter preset) has no column
    var whole = global.SideviewPipeline.isTableOp(operator);
    if (whole) this.currentFilter.colName = null;
    this.syncRowFilterButton();
    if (this.remote) {
      this.remote.spec.filter = whole ? { op: operator } : missingOptions(
        { col: this.sourceColName(colName), op: operator, val: String(value) }, opts);
      if (this.scrollContainer) this.scrollContainer.scrollTop = 0;
      this.resetRemote();
      return null; // the matching row count arrives asynchronously (onRemoteCount)
    }
    this.reapplyFilter();
    if (this.scrollContainer) this.scrollContainer.scrollTop = 0;
    this.render();
    return this.filteredIndices ? this.filteredIndices.length : 0;
  };

  // The card header's row-filter button says whether a preset is on (label and mark, not colour alone).
  VirtualTable.prototype.syncRowFilterButton = function () {
    var card = this.table && this.table.closest && this.table.closest('.sideview-card');
    var btn = card && card.querySelector('.sideview-row-filter-btn');
    if (!btn) return;
    var f = this.currentFilter;
    var on = !!f && global.SideviewPipeline.isTableOp(f.operator);
    var label = 'Row filters for ' + card.dataset.cardName +
      (on ? ': ' + global.SideviewPipeline.sayFilter({ op: f.operator }) : '');
    btn.classList.toggle('active', on);
    btn.setAttribute('aria-label', label);
    btn.setAttribute('title', label);
  };

  VirtualTable.prototype.clearFilter = function () {
    this.currentFilter = null;
    this.filteredIndices = null;
    this.syncRowFilterButton();
    if (this.remote) {
      this.remote.spec.filter = null;
      this.resetRemote();
      return;
    }
    this.render();
  };

  VirtualTable.prototype.reapplyFilter = function () {
    if (!this.currentFilter) {
      this.filteredIndices = null;
      return;
    }
    var self = this;
    var op = this.currentFilter.operator;
    var whole = global.SideviewPipeline.isTableOp(op);
    var columnValues = function (colName, colIndex) {
      var values = [];
      for (var i = 0; i < self.totalRows; i++) values.push(self.getCellValue(i, colName, colIndex));
      return whole || isUnaryOp(op) ? self.asMissing(colName, values) : values;
    };
    var columns = {}, types = {}, spec;
    if (whole) {
      this.colNames.forEach(function (name, c) {
        columns['c' + c] = columnValues(name, c);
        types['c' + c] = self.filterType(name);
      });
      spec = { op: op };
    } else {
      var colName = this.currentFilter.colName;
      columns.x = columnValues(colName, this.currentFilter.colIndex);
      types.x = this.filterType(colName);
      spec = missingOptions({ col: 'x', op: op, val: this.currentFilter.value }, this.currentFilter);
    }
    var kept = {};
    global.SideviewPipeline.filterRows(columns, types, spec)
      .forEach(function (row) { kept[row] = true; });

    var baseIndices = this.activeSortIndices !== null
      ? this.activeSortIndices
      : Array.from({ length: this.totalRows }, function (_, i) { return i; });
    this.filteredIndices = baseIndices.filter(function (idx) { return kept[idx]; });
  };

  VirtualTable.prototype.setColumnHighlight = function (colName, color) {
    if (!color || color === 'clear') {
      this.highlightedColumns.delete(colName);
    } else {
      this.highlightedColumns.set(colName, color);
    }
    this.render();
  };

  VirtualTable.prototype.setCellHighlight = function (rowIndex, colIndex, color) {
    var key = rowIndex + '_' + colIndex;
    if (!color || color === 'clear') {
      this.highlightedCells.delete(key);
    } else {
      this.highlightedCells.set(key, color);
    }
    this.render();
  };

  VirtualTable.prototype.clearHighlights = function () {
    this.highlightedColumns.clear();
    this.highlightedCells.clear();
    this.render();
  };

  VirtualTable.prototype.renameColumn = function (oldName, newName, colIndex) {
    if (colIndex !== undefined && colIndex !== null && colIndex >= 0 && colIndex < this.colNames.length) {
      this.colNames[colIndex] = newName;
    } else {
      var idx = this.colNames.indexOf(oldName);
      if (idx !== -1) {
        this.colNames[idx] = newName;
      }
    }
    if (this.data && typeof this.data === 'object' && !Array.isArray(this.data)) {
      if (this.data.hasOwnProperty(oldName) || this.data[oldName] !== undefined) {
        this.data[newName] = this.data[oldName];
        delete this.data[oldName];
      }
    }
    // the type goes with the column: another column may take the old name (a copy: colTypes is the card's)
    var types = Object.assign({}, this.colTypes);
    var type = types[oldName];
    delete types[oldName];
    if (type === undefined) delete types[newName]; else types[newName] = type;
    this.colTypes = types;
    if (this.sortState && this.sortState.colName === oldName) {
      this.sortState.colName = newName;
    }
    if (this.currentFilter && this.currentFilter.colName === oldName) {
      this.currentFilter.colName = newName;
    }
    if (this.highlightedColumns && this.highlightedColumns.has(oldName)) {
      var color = this.highlightedColumns.get(oldName);
      this.highlightedColumns.delete(oldName);
      this.highlightedColumns.set(newName, color);
    }
  };

  // ---- remote paging -------------------------------------------------------
  // Cards larger than the HTML preview fetch row windows from the R session
  // (input `sideview_rows_request` -> message `sideview_rows`), so scrolling,
  // sorting and filtering always reflect the full data.

  VirtualTable.prototype.enableRemote = function (cardId, totalRows, requestFn) {
    this.remote = {
      cardId: cardId,
      total: totalRows,
      count: totalRows,
      blockSize: 200,
      blocks: {},
      pending: {},
      version: 0,
      spec: { sort: null, filter: null },
      request: requestFn,
      active: totalRows > this.totalRows
    };
    if (this.remote.active) this.seedRemoteFromLocal();
    this.render();
  };

  // Rows already in the preview are the first rows in natural order.
  VirtualTable.prototype.seedRemoteFromLocal = function () {
    var r = this.remote;
    var full = Math.floor(this.totalRows / r.blockSize);
    for (var b = 0; b < full; b++) {
      var ids = [];
      for (var k = 0; k < r.blockSize; k++) ids.push(b * r.blockSize + k);
      r.blocks[b] = { ids: ids, local: true };
    }
  };

  VirtualTable.prototype.resetRemote = function () {
    var r = this.remote;
    r.version += 1;
    r.blocks = {};
    r.pending = {};
    this.activeSortIndices = null;
    this.filteredIndices = null;
    var specEmpty = !r.spec.sort && !r.spec.filter;
    r.active = !specEmpty || r.total > this.totalRows;
    if (specEmpty) {
      r.count = r.total;
      this.seedRemoteFromLocal();
    } else {
      this.requestBlock(0);
    }
    this.render();
  };

  VirtualTable.prototype.requestBlock = function (b) {
    var r = this.remote;
    if (!r || r.pending[b] || r.blocks[b] || typeof r.request !== 'function') return;
    r.pending[b] = true;
    var self = this;
    var version = r.version;
    var sent = r.request({
      card_id: r.cardId,
      version: r.version,
      offset: b * r.blockSize,
      limit: r.blockSize,
      sort: r.spec.sort,
      filter: r.spec.filter
    });
    if (sent === false) {
      // Shiny not connected yet (requests during page load): retry shortly.
      delete r.pending[b];
      if (!r.retryTimer) {
        r.retryTimer = setTimeout(function () {
          r.retryTimer = null;
          if (r.version === version) self.render();
        }, 250);
      }
    }
  };

  VirtualTable.prototype.remoteRowAt = function (i) {
    var r = this.remote;
    var b = Math.floor(i / r.blockSize);
    var block = r.blocks[b];
    if (!block) { this.requestBlock(b); return null; }
    var k = i - b * r.blockSize;
    if (k >= block.ids.length) return null;
    var self = this;
    var id = block.ids[k];
    if (block.local) {
      return { id: id, get: function (c) { return self.getCellValue(id, self.colNames[c], c); } };
    }
    return {
      id: id,
      get: function (c) {
        // Columns are keyed by source name; a UI rename keeps the position.
        var col = block.columns[self.sourceColNames[c]] || block.columns[block.names[c]];
        return col ? col[k] : '';
      }
    };
  };

  VirtualTable.prototype.receiveRows = function (msg) {
    var r = this.remote;
    if (!r || msg.version !== r.version) return;
    var b = Math.floor((msg.offset || 0) / r.blockSize);
    delete r.pending[b];
    var ids = msg.row_ids;
    if (ids === null || ids === undefined) ids = [];
    if (!Array.isArray(ids)) ids = [ids];
    var columns = {};
    var names = Object.keys(msg.columns || {});
    names.forEach(function (n) {
      var v = msg.columns[n];
      columns[n] = Array.isArray(v) ? v : [v];
    });
    r.blocks[b] = { ids: ids, columns: columns, names: names };
    var countChanged = r.count !== msg.total || b === 0;
    r.count = msg.total;
    this.render();
    if (countChanged && typeof this.onRemoteCount === 'function') this.onRemoteCount(msg.total, r.total);
    (this._blockListeners || []).slice().forEach(function (fn) {
      try { fn(b); } catch (e) { /* a listener never breaks the table */ }
    });
  };

  VirtualTable.prototype.destroy = function () {
    if (this.scrollContainer && typeof this.scrollContainer.removeEventListener === 'function' && this._scrollHandler) {
      this.scrollContainer.removeEventListener('scroll', this._scrollHandler);
    }
    this._blockListeners = [];
  };

  var engineSeqCounter = 0;

  function SideviewEngine(containerElement, options) {
    var self = this;
    this._engSeq = ++engineSeqCounter;
    this.container = typeof containerElement === 'string'
      ? document.querySelector(containerElement)
      : containerElement;

    if (!this.container) {
      throw new Error('Sideview container element not found');
    }

    this.options = Object.assign({
      snapThreshold: 20,
      snapToEdge: true,
      minScale: 0.15,
      maxScale: 3.5,
      // 'standalone' (gadget / full page) or 'embedded' (htmlwidget in a document)
      mode: 'standalone',
      cards: []
    }, options);

    // Namespace prefix of this engine's Shiny inputs and routed messages:
    // options.ns (a module), else data-sv-ns on the container, else "" (the gadget).
    var dataNs = this.container.getAttribute ? this.container.getAttribute('data-sv-ns') : null;
    this.ns = typeof this.options.ns === 'string' ? this.options.ns
      : (typeof dataNs === 'string' ? dataNs : '');
    this._handlers = {};
    this._registeredAs = null;

    // Global (window/document) listeners registered through listenGlobal() are
    // removed again by destroy(), so re-rendered widgets don't leak handlers.
    this._globalListeners = [];
    this._rafPending = false;
    this._portDownHandled = null;

    this.cards = new Map();
    this.connections = [];
    this.activePort = null;
    this.selectedColor = null;
    this.syncScrollCards = new Set();
    this.isSyncingScroll = false;
    this.panzoom = null;
    this.generatedCode = '';
    this.suggestedConnections = [];
    // a dm's keys, kept so Show keys can draw them again
    this.dmRows = [];
    // true when a card change took drawn dm lines away and the keys that follow have not come yet
    this._dmDropped = false;
    this.lastDiscrepancy = null;
    // Join diagnostics by join signature (tables + keys); see joinDiagFor().
    this.joinDiag = {};
    this.joinDiagPending = {};
    // the checks asked for quietly (a declared foreign key the Validation rules view counts): no facts yet
    this.joinDiagQuiet = {};
    // Validation rules (the inspector's, exported as a pointblank script) and their row counts by ruleId()
    this.rules = [];
    this.ruleChecks = {};
    this.rulePending = {};
    // the Rules block: its open form, where the focus goes after a redraw, counts still to be spoken
    this.ruleForm = null;
    this._rulesFocus = null;
    this._rulesWaiting = {};
    // The spec check (E5, from R): the spec ({label, layout, unavailable?} | null), each card's finding
    // by card id, the script (gadget, or the widget with spec_code = TRUE) and the last notice
    this.spec = null;
    this.specCards = {};
    this.specCode = null;
    this.specNotice = null;
    // SUPP-- merge checks by step key, the latest request id per key, and what each id asked for
    this.suppChecks = {};
    this.suppReq = {};
    this.suppPending = {};
    this._suppSeq = 0;
    // the report at the top of the Discrepancy tab: {kind: 'join' | 'supp', id} (the latest shown)
    this.reportFocus = null;
    this._seenJoins = {};
    this.colProfiles = {};
    this.colProfilePending = {};
    this.joinCheckStepId = null;
    // Derived cards (the rows behind a check count): requests waiting for R, the buttons of the report
    // on show (by a per-render id), the card an offer made, cards an opened state placed, and the guards
    // of reconcileDerived()
    this.derivePending = {};
    this._deriveSeq = 0;
    this._deriveOffers = {};
    this._deriveSig = {};
    this._deriveFailed = {};
    this._deriveSkip = {};
    this._deriveSkipTimer = null;
    // tables R removed (a cascade, a failed rebuild): not asked of R again until an input has left and come back
    this._rRemoved = {};
    this._derivePendTimer = null;
    this._pendingGeo = {};
    this._forgot = {};
    this._reconTimer = null;
    this._reconciling = false;
    this._cardSig = '';
    // Live-region announcements (see announce()); the last 50 messages are kept for tests.
    this.announceLog = [];
    this._accessSubs = [];
    // The Accessible canvas state, resolved once here (see accessOn()); only setAccess() changes it.
    this._access = resolveAccess(this);
    // 'canvas' | 'list' (see setView); the list view is built the first time it is shown.
    this.view = 'canvas';
    this.listView = null;
    this._hiddenGeom = null;
    this._pendingView = null;
    this._annQueue = [];
    this._annTimer = null;
    this._annNextAt = 0;
    this._annPrev = null;
    this._annSteps = [];
    this._annRepTimer = null;
    this._annDestroyed = false;
    this._annWatch = {};

    // The composable pipeline is the single source of the generated code.
    if (!global.SideviewPipeline) {
      throw new Error('sideview: sv-pipeline.js must be loaded before sideview.js');
    }
    this.ruleDraft = null;
    // the join step whose Columns picker is open (one at a time, never beside the rule row)
    this.colsOpen = null;
    this.dmOpen = false;  // the drawer's Data model view
    this.pbOpen = false;  // the drawer's Validation rules view
    this.specOpen = false;  // the drawer's Spec check view
    // the starting style of the generated code: option (widget), data attribute (gadget), else dplyr;
    // a loaded state's own style wins over it (see applyState)
    this.initialStyle = this.options.codeStyle ||
      (this.container.getAttribute ? this.container.getAttribute('data-sv-code-style') : null) || 'dplyr';
    this.pipeline = new global.SideviewPipeline.Pipeline({
      pipe: this.options.pipe,
      style: this.initialStyle,
      onChange: function (_p, label) {
        if (label === 'undo' || label === 'redo') {
          self.forgetSuppChecks(null);
          self.syncSplinesToJoins();
          self.redrawDmKeysAfterUndo();
        }
        self.announceStepChange(label);
        self.renderPipeline();
        // a join check result is not a change of the work; everything else is
        if (label !== 'checks') self.scheduleSnapshot();
        if (label !== 'checks') self.reconcileDerived();
      }
    });

    this.initDOM();
    this.ensureAnnouncer();
    // Focusable (not in the tab order) so clicks give it keyboard focus.
    if (!this.container.hasAttribute('tabindex')) this.container.setAttribute('tabindex', '-1');
    this.ensureToolbarExtras();
    this.applyThemeVars(this.options.themeVars);
    this.applyTheme(this.options.theme || this.container.getAttribute('data-sv-theme') || 'auto');
    this.ensureDrawer();
    hydrateIcons(this.container);
    this.initPanzoom();
    this.onAccessChange(function (on) { self.applyZoomFloor(on); });
    this.onAccessChange(function (on) { self.applyAccessLayout(on); });
    this.initEventListeners();
    this.initExistingCards();

    if (this.options.cards && this.options.cards.length > 0) {
      this.options.cards.forEach(function (cardData, index) {
        self.addCard(cardData, index);
      });
    }

    if (this.options.pipeline) {
      // not a workspace state: a pipeline without a style keeps the engine's starting style
      this.pipeline.load(Object.assign({}, this.options.pipeline, { style: this.options.pipeline.style || this.initialStyle }));
      this.pipeline.undoStack = [];
    }
    this.renderPipeline();

    var saved = initialState(this);
    if (saved) {
      var restoredOut = this.applyState(saved);
      if (restoredOut.missing.length) this.showToast(stateSummary(restoredOut), 'warning');
    }
    // the spec check results R embedded (gadget) or passed (widget): badges, inspector, list view
    var specPayload = initialSpec(this);
    if (specPayload) this.setSpec(specPayload);

    // The Accessible canvas class, from the stored choice / R default (no announcement at start).
    if (this.container.classList) this.container.classList.toggle('sv-access', this.accessOn());
    // The keyboard model of the Accessible canvas (sv-access.js), when that script is loaded.
    if (typeof global.SideviewAccess === 'function') this.access = new global.SideviewAccess(this);
    this.registerShinyHandlers();
    this.initMinimap();
    this.initLayoutObserver();
    // The starting view. A restored state's view.mode (applyState) wins over the `view` argument.
    // Applied after the first layout, so the cards are measured while visible; silent: nothing is
    // announced and focus stays where it is.
    var startView = this._pendingView || this.options.view ||
      (this.container.getAttribute ? this.container.getAttribute('data-sv-view') : null);
    this._pendingView = null;
    if (startView === 'list') this.setView('list', { silent: true });
    // A widget carries a dm's keys: they are drawn once the cards are laid out, after any restored state.
    this._pendingDm = this.options.suggestions || null;
    this.drawPendingDm();

    // Registered last: an engine whose setup threw never replaces a working one for this ns.
    this.registerEngine();

    // A module tells R it is ready (R then sends its cards) and reports its work back.
    this._constructed = true;
    if (typeof this.options.ns === 'string') {
      this.sendReady(0);
      this.scheduleSnapshot();
    }
  }

  // ---- icons ----------------------------------------------------------------
  // Inline SVG icons (paths after Lucide, ISC/MIT licensed). Emoji and Unicode
  // glyphs render inconsistently in the Windows RStudio Viewer, so every icon
  // goes through icon(). Server-rendered markup carries data-sv-icon
  // placeholders that hydrateIcons() fills in.
  var ICONS = {
    maximize: '<polyline points="15 3 21 3 21 9"/><polyline points="9 21 3 21 3 15"/><line x1="21" y1="3" x2="14" y2="10"/><line x1="3" y1="21" x2="10" y2="14"/>',
    restore: '<polyline points="4 14 10 14 10 20"/><polyline points="20 10 14 10 14 4"/><line x1="14" y1="10" x2="21" y2="3"/><line x1="3" y1="21" x2="10" y2="14"/>',
    link: '<path d="M10 13a5 5 0 0 0 7.54.54l3-3a5 5 0 0 0-7.07-7.07l-1.72 1.71"/><path d="M14 11a5 5 0 0 0-7.54-.54l-3 3a5 5 0 0 0 7.07 7.07l1.71-1.71"/>',
    minus: '<line x1="5" y1="12" x2="19" y2="12"/>',
    plus: '<line x1="12" y1="5" x2="12" y2="19"/><line x1="5" y1="12" x2="19" y2="12"/>',
    filter: '<polygon points="22 3 2 3 10 12.46 10 19 14 21 14 12.46 22 3"/>',
    sort: '<path d="m21 16-4 4-4-4"/><path d="M17 20V4"/><path d="m3 8 4-4 4 4"/><path d="M7 4v16"/>',
    sortAsc: '<path d="m5 12 7-7 7 7"/><path d="M12 19V5"/>',
    sortDesc: '<path d="M12 5v14"/><path d="m19 12-7 7-7-7"/>',
    fullscreen: '<path d="M8 3H5a2 2 0 0 0-2 2v3"/><path d="M21 8V5a2 2 0 0 0-2-2h-3"/><path d="M3 16v3a2 2 0 0 0 2 2h3"/><path d="M16 21h3a2 2 0 0 0 2-2v-3"/>',
    sparkles: '<path d="m12 3-1.9 5.8a2 2 0 0 1-1.3 1.3L3 12l5.8 1.9a2 2 0 0 1 1.3 1.3L12 21l1.9-5.8a2 2 0 0 1 1.3-1.3L21 12l-5.8-1.9a2 2 0 0 1-1.3-1.3Z"/>',
    close: '<path d="M18 6 6 18"/><path d="m6 6 12 12"/>',
    undo: '<path d="M3 7v6h6"/><path d="M21 17a9 9 0 0 0-9-9 9 9 0 0 0-6 2.3L3 13"/>',
    redo: '<path d="M21 7v6h-6"/><path d="M3 17a9 9 0 0 1 9-9 9 9 0 0 1 6 2.3l3 2.7"/>',
    chevronUp: '<path d="m18 15-6-6-6 6"/>',
    chevronDown: '<path d="m6 9 6 6 6-6"/>',
    trash: '<path d="M3 6h18"/><path d="M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6"/><path d="M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2"/>',
    sun: '<circle cx="12" cy="12" r="4"/><path d="M12 2v2"/><path d="M12 20v2"/><path d="m4.93 4.93 1.41 1.41"/><path d="m17.66 17.66 1.41 1.41"/><path d="M2 12h2"/><path d="M20 12h2"/><path d="m6.34 17.66-1.41 1.41"/><path d="m19.07 4.93-1.41 1.41"/>',
    moon: '<path d="M12 3a6 6 0 0 0 9 9 9 9 0 1 1-9-9Z"/>',
    check: '<path d="M20 6 9 17l-5-5"/>',
    inspect: '<path d="M3 3v16a2 2 0 0 0 2 2h16"/><path d="M18 17V9"/><path d="M13 17V5"/><path d="M8 17v-3"/>',
    download: '<path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/><path d="m7 10 5 5 5-5"/><path d="M12 15V3"/>',
    alert: '<path d="m21.73 18-8-14a2 2 0 0 0-3.48 0l-8 14A2 2 0 0 0 4 21h16a2 2 0 0 0 1.73-3"/><path d="M12 9v4"/><path d="M12 17h.01"/>',
    list: '<line x1="8" y1="6" x2="21" y2="6"/><line x1="8" y1="12" x2="21" y2="12"/><line x1="8" y1="18" x2="21" y2="18"/><line x1="3" y1="6" x2="3.01" y2="6"/><line x1="3" y1="12" x2="3.01" y2="12"/><line x1="3" y1="18" x2="3.01" y2="18"/>',
    save: '<path d="M15.2 3a2 2 0 0 1 1.4.6l3.8 3.8a2 2 0 0 1 .6 1.4V19a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2z"/><path d="M17 21v-7a1 1 0 0 0-1-1H8a1 1 0 0 0-1 1v7"/><path d="M7 3v4a1 1 0 0 0 1 1h7"/>',
    folderOpen: '<path d="m6 14 1.5-2.9A2 2 0 0 1 9.24 10H20a2 2 0 0 1 1.94 2.5l-1.54 6a2 2 0 0 1-1.95 1.5H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h3.9a2 2 0 0 1 1.69.9l.81 1.2a2 2 0 0 0 1.67.9H18a2 2 0 0 1 2 2v2"/>',
    search: '<circle cx="11" cy="11" r="8"/><path d="m21 21-4.3-4.3"/>',
    map: '<path d="M14.106 5.553a2 2 0 0 0 1.788 0l3.659-1.83A1 1 0 0 1 21 4.619v12.764a1 1 0 0 1-.553.894l-4.553 2.277a2 2 0 0 1-1.788 0l-4.212-2.106a2 2 0 0 0-1.788 0l-3.659 1.83A1 1 0 0 1 3 19.381V6.618a1 1 0 0 1 .553-.894l4.553-2.277a2 2 0 0 1 1.788 0z"/><path d="M15 5.764v15"/><path d="M9 3.236v15"/>',
    calendar: '<path d="M8 2v4"/><path d="M16 2v4"/><rect width="18" height="18" x="3" y="4" rx="2"/><path d="M3 10h18"/>',
    merge: '<circle cx="18" cy="18" r="3"/><circle cx="6" cy="6" r="3"/><path d="M6 21V9a9 9 0 0 0 9 9"/>',
    keyboard: '<rect width="20" height="16" x="2" y="4" rx="2"/><path d="M6 8h.01"/><path d="M10 8h.01"/><path d="M14 8h.01"/><path d="M18 8h.01"/><path d="M8 12h.01"/><path d="M12 12h.01"/><path d="M16 12h.01"/><path d="M7 16h10"/>'
  };

  function icon(name) {
    var body = ICONS[name];
    if (!body) return '';
    return '<svg class="sv-icon" viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" ' +
      'stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false">' +
      body + '</svg>';
  }

  // Swap the icon shown inside an element (e.g. sort state changes).
  function setIcon(el, name) {
    if (!el) return;
    el.innerHTML = icon(name);
    el.dataset.svIcon = name;
  }

  // Fill empty [data-sv-icon] placeholders emitted by the R-side UI.
  function hydrateIcons(root) {
    if (!root || !root.querySelectorAll) return;
    root.querySelectorAll('[data-sv-icon]').forEach(function (el) {
      if (!el.firstElementChild && ICONS[el.dataset.svIcon]) el.innerHTML = icon(el.dataset.svIcon);
    });
  }

  // ---- small shared helpers -------------------------------------------------

  // True when el can take focus by itself: any tabindex, or an enabled native control.
  function canTakeFocus(el) {
    if (!el || !el.getAttribute) return false;
    if (el.getAttribute('tabindex') !== null) return true;
    if (el.disabled) return false;
    var tag = (el.tagName || '').toLowerCase();
    if (tag === 'a') return el.hasAttribute('href');
    return tag === 'button' || tag === 'input' || tag === 'select' || tag === 'textarea' ||
      el.isContentEditable === true;
  }

  function escapeHtml(value) {
    return String(value == null ? '' : value)
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;')
      .replace(/'/g, '&#39;');
  }

  function cssEscape(value) {
    var s = String(value == null ? '' : value);
    if (global.CSS && typeof global.CSS.escape === 'function') return global.CSS.escape(s);
    return s.replace(/["\\\]\[]/g, '\\$&');
  }

  // The column port under a pointer event. The connector SVG layer sits above
  // the cards, so a spline ending on a port can be the event target instead.
  function portFromEvent(e) {
    var t = e.target;
    var port = t && t.closest ? t.closest('.sideview-col-port') : null;
    if (port) return port;
    if (!t || !t.closest || !t.closest('.sideview-connector-svg')) return null;
    return portAtPoint(e.clientX, e.clientY, false);
  }

  // Port at a viewport point, looking through connector splines. With
  // `allowHeader`, a column header under the point maps to its port.
  function portAtPoint(x, y, allowHeader) {
    if (typeof document === 'undefined' || !document.elementsFromPoint) return null;
    var hits = document.elementsFromPoint(x, y) || [];
    for (var i = 0; i < hits.length; i++) {
      var el = hits[i];
      if (!el.closest) continue;
      if (el.classList.contains('sideview-col-port')) return el;
      // The first element below the splines decides.
      if (!el.closest('.sideview-connector-svg')) {
        var th = allowHeader ? el.closest('th') : null;
        return th ? th.querySelector('.sideview-col-port') : null;
      }
    }
    return null;
  }

  // Pair a visible spline with its click target in the hit layer. The visible
  // path ignores the pointer; the hit path forwards hover and click to it.
  function attachHitPath(engine, path) {
    if (!engine.hitSvg) return null;
    var hit = document.createElementNS('http://www.w3.org/2000/svg', 'path');
    hit.setAttribute('class', 'sideview-connector-hit');
    if (path.dataset.connId) hit.dataset.connId = path.dataset.connId;
    var title = path.querySelector('title');
    if (title) hit.appendChild(title);
    // A suggestion group (a CDISC key set) lights up as one: hover on a member marks all.
    function setHover(on) {
      var g = path.dataset.group;
      var members = [path];
      if (g && engine.svg) {
        members = [];
        var all = engine.svg.querySelectorAll('.sideview-spline-suggested-cdisc');
        for (var i = 0; i < all.length; i++) if (all[i].dataset.group === g) members.push(all[i]);
      }
      members.forEach(function (m) { m.classList.toggle('is-hover', on); });
    }
    hit.addEventListener('mouseenter', function () { setHover(true); });
    hit.addEventListener('mouseleave', function () { setHover(false); });
    if (path.dataset.suggested) {
      hit.addEventListener('click', function (e) {
        e.stopPropagation();
        path.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
      });
    }
    hit._svVisible = path;
    path._svHit = hit;
    engine.hitSvg.appendChild(hit);
    return hit;
  }

  function pruneHitPaths(engine) {
    if (!engine.hitSvg) return;
    var hits = engine.hitSvg.querySelectorAll('.sideview-connector-hit');
    for (var i = 0; i < hits.length; i++) {
      var v = hits[i]._svVisible;
      if (!v || !v.parentNode) hits[i].parentNode.removeChild(hits[i]);
    }
  }

  // The pre-clipboard-API way: select a throwaway field and run the copy command.
  // It works in a frame that has no clipboard-write permission. The field goes in
  // `host` so that it stays inside any dialog or fullscreen element.
  function copyBySelection(text, host) {
    var previous = document.activeElement;
    var field = document.createElement('textarea');
    field.className = 'sideview-copy-buffer';
    field.value = text;
    field.setAttribute('readonly', '');
    field.setAttribute('aria-hidden', 'true');
    field.setAttribute('tabindex', '-1');
    host.appendChild(field);
    var ok = false;
    try {
      field.focus({ preventScroll: true });
      field.select();
      ok = document.execCommand('copy') === true;
    } catch (err) {
      ok = false;
    }
    host.removeChild(field);
    if (previous && previous.focus) previous.focus({ preventScroll: true });
    return ok;
  }

  // Resolves to true only if the text was copied. writeText() is refused in some
  // viewer frames, so any failure falls back to copyBySelection().
  function copyText(text, host) {
    function fallback() { return copyBySelection(text, host); }
    if (!(navigator.clipboard && navigator.clipboard.writeText)) return Promise.resolve(fallback());
    try {
      return navigator.clipboard.writeText(text).then(function () { return true; }, fallback);
    } catch (err) {
      return Promise.resolve(fallback());
    }
  }

  // Shown in the code panel when there is nothing to run. It is display text
  // only and must never become the generated code.
  var CODE_PLACEHOLDER = '# Connect two columns to generate pipeline code';
  function isNoCode(code) {
    if (code === null || code === undefined) return true;
    var t = String(code).trim();
    return t === '' || t === CODE_PLACEHOLDER;
  }

  // ---- full table vs preview -------------------------------------------------
  // A lazy card holds a preview of a larger table. The gadget asks R for the whole table
  // (data-rows-basis="full") unless the link was lost ("preview"); the widget never can.

  function fmtCount(n) { return n == null || !isFinite(Number(n)) ? '?' : Number(n).toLocaleString('en-US'); }

  function previewBadgeText(shown, total) {
    return 'First ' + fmtCount(shown) + ' of ' + fmtCount(total) + ' rows';
  }

  // Rows held in a card's data: columns as arrays, or an array of row objects.
  function previewRowCount(data) {
    if (!data) return null;
    if (Array.isArray(data)) return data.length;
    var keys = Object.keys(data);
    if (!keys.length) return 0;
    var first = data[keys[0]];
    return Array.isArray(first) ? first.length : 1;
  }

  /** True row count of a table: a card element (data-table-rows) or widget card data (totalRows). */
  function tableRows(card) {
    if (!card) return NaN;
    if (card.dataset) {
      var n = parseInt(card.dataset.tableRows, 10);
      if (!isNaN(n)) return n;
      return card._virtualTable ? card._virtualTable.totalRows : NaN;
    }
    return card.totalRows != null ? Number(card.totalRows) : NaN;
  }

  /** 'full' when R answers from the whole table; 'preview' for the rows on the canvas only. */
  function rowsBasis(cardEl) {
    return (cardEl && cardEl.dataset && cardEl.dataset.rowsBasis) || 'full';
  }

  function isFullLazy(cardEl) {
    return !!(cardEl && cardEl.dataset && cardEl.dataset.lazy) && rowsBasis(cardEl) === 'full';
  }

  /** What a check that only saw part of a table was based on; '' when it saw all of it. */
  function basisNoteText(parts) {
    var cut = parts.filter(function (p) { return p.n < p.total; });
    if (!cut.length) return '';
    var same = cut.every(function (p) { return p.n === cut[0].n; });
    return same ? 'Based on the first ' + fmtCount(cut[0].n) + ' rows' :
      'Based on the first ' + cut.map(function (p) { return fmtCount(p.n) + ' rows of ' + p.name; }).join(' and ');
  }

  /** The note under a check that only saw part of a table; '' when it saw all of it. */
  function basisNoteHtml(parts) {
    var text = basisNoteText(parts);
    return text ? '<p class="sideview-basis-note">' + escapeHtml(text) + '</p>' : '';
  }

  /**
   * Lazy cards among `names` as basis parts ({n, total, name}): the rows held on the canvas
   * (data-preview-rows) and the true row count. Checks that R runs on card$data (discrepancy,
   * Auto Map) see only these rows.
   */
  function previewParts(engine, names) {
    var parts = [];
    names.forEach(function (name) {
      if (!name) return;
      var el = engine.cardElByName(name);
      if (!el || !(el.dataset.lazy || el.dataset.truncated)) return;
      var n = parseInt(el.dataset.previewRows, 10), total = tableRows(el);
      if (!isNaN(n) && !isNaN(total)) parts.push({ n: n, total: total, name: name });
    });
    return parts;
  }

  function asArray(x) {
    if (x === null || x === undefined) return [];
    return Array.isArray(x) ? x : [x];
  }

  // Data frames arrive column-wise ({x: [...], y: [...]}); turn them into rows.
  function rowsFromColumns(x) {
    if (x === null || x === undefined) return [];
    if (Array.isArray(x)) return x;
    if (typeof x !== 'object') return [];
    var keys = Object.keys(x);
    if (!keys.length) return [];
    var n = 0;
    keys.forEach(function (k) { n = Math.max(n, asArray(x[k]).length); });
    var rows = [];
    for (var i = 0; i < n; i++) {
      var row = {};
      keys.forEach(function (k) { row[k] = asArray(x[k])[i]; });
      rows.push(row);
    }
    return rows;
  }

  // ---- Shiny transport: namespaced inputs and an ns-routed engine registry ------
  // Every input an engine sends is prefixed with its namespace; every R message
  // carries `ns` and reaches the engine registered under it. Only module engines
  // (a string ns) and the gadget (mode 'standalone', key "") register, so an
  // embedded htmlwidget never receives or steals R messages.
  SideviewEngine.prototype.send = function (name, value) {
    return sendToShiny(this.ns + name, value);
  };

  /** True when an R session backs this engine: the gadget, or a module. */
  SideviewEngine.prototype.hasR = function () {
    if (typeof global.Shiny === 'undefined') return false;
    return typeof this.options.ns === 'string' || this.options.mode !== 'embedded';
  };

  SideviewEngine.prototype.registerEngine = function () {
    var registers = typeof this.options.ns === 'string' || this.options.mode === 'standalone';
    if (!registers) return;
    var reg = global.__sideviewEngines = global.__sideviewEngines || {};
    var old = reg[this.ns];
    if (old && old !== this && typeof old.destroy === 'function') {
      try { old.destroy(); } catch (e) {}
    }
    reg[this.ns] = this;
    this._registeredAs = this.ns;
  };

  SideviewEngine.prototype.unregisterEngine = function () {
    var reg = global.__sideviewEngines;
    if (reg && this._registeredAs !== null && reg[this._registeredAs] === this) {
      delete reg[this._registeredAs];
    }
    this._registeredAs = null;
  };

  /** Register fn for a message type; Shiny sees one handler per type, which routes by data.ns. */
  SideviewEngine.prototype.onMessage = function (type, fn) {
    this._handlers[type] = fn;
    var routed = global.__sideviewRouted = global.__sideviewRouted || {};
    if (routed[type]) return;
    routed[type] = true;
    global.Shiny.addCustomMessageHandler(type, function (data) {
      var reg = global.__sideviewEngines || {};
      Object.keys(reg).forEach(function (k) {
        var c = reg[k] && reg[k].container;
        if (c && c.isConnected === false) {
          var gone = reg[k];
          delete reg[k];
          try { if (typeof gone.destroy === 'function') gone.destroy(); } catch (e) {}
        }
      });
      var key = (data && typeof data.ns === 'string') ? data.ns : '';
      var target = reg[key];
      if (!target || typeof target._handlers[type] !== 'function') {
        if (typeof console !== 'undefined' && console.warn) {
          console.warn('[Sideview] no engine for message "' + type + '" (ns "' + key + '")');
        }
        return;
      }
      target._handlers[type](data);
    });
  };

  SideviewEngine.prototype.listenGlobal = function (target, type, fn, opts) {
    target.addEventListener(type, fn, opts);
    this._globalListeners.push([target, type, fn, opts]);
  };

  // Batch connector redraws into one per animation frame.
  SideviewEngine.prototype.scheduleConnectorUpdate = function () {
    var self = this;
    if (this._rafPending) return;
    if (typeof global.requestAnimationFrame !== 'function') {
      this.updateConnectors();
      this.renderMinimap();
      return;
    }
    this._rafPending = true;
    global.requestAnimationFrame(function () {
      self._rafPending = false;
      self.updateConnectors();
      self.activePopoverReposition();
      self.renderMinimap();
    });
  };

  // Publish chrome sizes as CSS variables so the drawer and AI bar never
  // overlap the top bar, whatever the window width.
  SideviewEngine.prototype.initLayoutObserver = function () {
    var self = this;
    var topbar = this.container.querySelector('.sideview-topbar');
    var aiBar = this.container.querySelector('.sideview-ai-bar');
    var setVar = function (name, value) {
      if (self.container.style && typeof self.container.style.setProperty === 'function') {
        self.container.style.setProperty(name, value);
      }
    };
    var publish = function () {
      if (topbar) setVar('--sv-topbar-h', topbar.offsetHeight + 'px');
      if (aiBar) setVar('--sv-aibar-h', aiBar.offsetHeight + 'px');
      self.container.classList.toggle('sv-narrow', self.container.clientWidth < 720);
      // Below this width the centred AI bar reaches the minimap's corner, so
      // the minimap moves up above it.
      self.container.classList.toggle('sv-compact', self.container.clientWidth < 1040);
      if (self.cards) self.freezeAllCardSizes();
      // First layout with a real size (a widget can start hidden in a tab). Not while the list
      // view is showing: the canvas is hidden then and every card would measure 0 x 0, so
      // setView('canvas') runs the deferred layout instead.
      if (self._needsInitialLayout && self.view !== 'list' && self.container.clientWidth > 0) {
        self._needsInitialLayout = false;
        if (self.arrangeCards(true) && !self._restoredView) self.fitAll({ maxScale: 1, minScale: Math.max(READABLE_SCALE, self.minScaleNow()) });
        self.scheduleSnapshot();
      }
      self.drawPendingDm();
      self.scheduleConnectorUpdate();
    };
    this._needsInitialLayout = true;
    publish();
    if (typeof global.ResizeObserver === 'function') {
      this._resizeObserver = new global.ResizeObserver(publish);
      this._resizeObserver.observe(this.container);
      if (topbar) this._resizeObserver.observe(topbar);
      if (aiBar) this._resizeObserver.observe(aiBar);
    } else {
      this.listenGlobal(global, 'resize', publish);
    }
  };

  // ---- canvas layout ---------------------------------------------------------

  // Automatic layout never zooms out further than this, so table text stays
  // readable; anything beyond is reached by panning.
  var READABLE_SCALE = 0.5;

  // Bottom of the floating top chrome (toolbar, palette), in container pixels.
  SideviewEngine.prototype.chromeTop = function () {
    var cRect = this.container.getBoundingClientRect();
    var bottom = 0;
    var els = this.container.querySelectorAll('.sideview-topbar, .sideview-toolbar, .sideview-palette');
    for (var i = 0; i < els.length; i++) {
      var r = els[i].getBoundingClientRect();
      if (!r.width || !r.height || r.top - cRect.top > cRect.height / 3) continue;
      bottom = Math.max(bottom, r.bottom - cRect.top);
    }
    return bottom;
  };

  // Space kept clear at the bottom for the AI bar, in container pixels.
  SideviewEngine.prototype.chromeBottom = function () {
    var ai = this.container.querySelector('.sideview-ai-bar');
    if (!ai || !ai.offsetHeight) return 16;
    var cRect = this.container.getBoundingClientRect();
    return Math.max(16, cRect.bottom - ai.getBoundingClientRect().top + 12);
  };

  // Lay cards out in rows below the top chrome. Every column count is tried and
  // the one that fits the window at the largest zoom wins (ties go to more
  // columns, so tables stay side by side). With `onlyAuto`, only cards without
  // a saved position move, placed under the others. Returns true if any moved.
  SideviewEngine.prototype.arrangeCards = function (onlyAuto) {
    var gap = 32;
    var left = 24;
    var moving = [];
    var fixedBottom = null;
    this.cards.forEach(function (card) {
      var el = card.element;
      if (!el || el.classList.contains('is-maximized')) return;
      if (!onlyAuto || el.dataset.autoPlace === 'true') {
        moving.push(card);
      } else {
        var b = (parseFloat(el.style.top) || 0) + el.offsetHeight;
        fixedBottom = fixedBottom === null ? b : Math.max(fixedBottom, b);
      }
    });
    if (!moving.length) return false;

    var top = fixedBottom === null ? this.chromeTop() + 16 : fixedBottom + gap;
    var sizes = moving.map(function (card) {
      return { w: card.element.offsetWidth, h: card.element.offsetHeight };
    });
    var layout = function (cols) {
      var pos = [], x = left, y = top, rowH = 0, maxX = left;
      sizes.forEach(function (sz, i) {
        if (i > 0 && i % cols === 0) { x = left; y += rowH + gap; rowH = 0; }
        pos.push({ x: x, y: y });
        x += sz.w + gap;
        maxX = Math.max(maxX, x - gap);
        rowH = Math.max(rowH, sz.h);
      });
      return { pos: pos, w: maxX - left, h: y + rowH - top };
    };
    var availW = Math.max(this.container.clientWidth - 2 * left, 1);
    var availH = Math.max(this.container.clientHeight - (this.chromeTop() + 16) - this.chromeBottom(), 1);
    // Below READABLE_SCALE the view stops shrinking and the user pans; then a
    // layout whose width still fits wins, so panning is vertical only.
    var best = null;
    for (var cols = 1; cols <= sizes.length; cols++) {
      var l = layout(cols);
      var fit = Math.min(1, availW / Math.max(l.w, 1), availH / Math.max(l.h, 1));
      var widthOk = l.w * Math.max(fit, READABLE_SCALE) <= availW + 1;
      var better = !best || (widthOk && !best.widthOk) ||
        (widthOk === best.widthOk && fit >= best.fit - 1e-6);
      if (better) best = { fit: fit, widthOk: widthOk, pos: l.pos };
    }
    moving.forEach(function (card, i) {
      var el = card.element;
      var p = best.pos[i];
      el.style.left = p.x + 'px';
      el.style.top = p.y + 'px';
      card.x = p.x;
      card.y = p.y;
      delete el.dataset.autoPlace;
    });
    this.scheduleConnectorUpdate();
    return true;
  };

  // Zoom and pan so every card is visible between the top chrome and the AI
  // bar. `maxScale` stops small layouts being blown up; `minScale` keeps text
  // readable (the rest stays reachable by panning).
  SideviewEngine.prototype.fitAll = function (opts) {
    opts = opts || {};
    var pz = this.panzoom;
    if (!pz || typeof pz.zoom !== 'function' || typeof pz.pan !== 'function' || !this.cards.size) return;
    var minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
    this.cards.forEach(function (card) {
      var el = card.element;
      if (!el || el.classList.contains('is-maximized')) return;
      var l = parseFloat(el.style.left) || 0;
      var t = parseFloat(el.style.top) || 0;
      minX = Math.min(minX, l);
      minY = Math.min(minY, t);
      maxX = Math.max(maxX, l + el.offsetWidth);
      maxY = Math.max(maxY, t + el.offsetHeight);
    });
    if (!isFinite(minX)) return;
    var margin = 24;
    var top = this.chromeTop() + 16;
    var availW = this.container.clientWidth - 2 * margin;
    var availH = this.container.clientHeight - top - this.chromeBottom();
    if (availW <= 0 || availH <= 0) return;
    var s = Math.min(availW / Math.max(maxX - minX, 1), availH / Math.max(maxY - minY, 1));
    var lo = Math.max(opts.minScale || 0, this.minScaleNow());
    var hi = Math.min(opts.maxScale || this.options.maxScale, this.options.maxScale);
    s = Math.min(Math.max(s, lo), hi);
    var fc = this.accessOn() ? this.focusedCard() : null;
    if (fc && !fc.classList.contains('is-maximized')) {
      // keep the focused card where it is on screen while the zoom changes
      var cr = fc.getBoundingClientRect();
      var kr = this.container.getBoundingClientRect();
      pz.zoomToPoint(s, { clientX: cr.left + cr.width / 2, clientY: cr.top + cr.height / 2 });
      var pn = pz.getPan();
      var dx = (kr.left + kr.width / 2) - (cr.left + cr.width / 2);
      var dy = (kr.top + kr.height / 2) - (cr.top + cr.height / 2);
      pz.pan(pn.x + dx, pn.y + dy);
      return;
    }
    pz.zoom(s);
    pz.pan(margin - minX * s, top - minY * s);
  };

  // Zoom and pan so one card fills the free canvas area (between the top chrome
  // and the AI bar), then flash it. A card too big to fit at a readable zoom is
  // shown from its top-left corner.
  SideviewEngine.prototype.zoomToCard = function (el) {
    var pz = this.panzoom;
    if (!el || !pz || typeof pz.zoom !== 'function' || typeof pz.pan !== 'function') return false;
    if (el.classList.contains('is-maximized')) return false;
    var l = parseFloat(el.style.left) || 0;
    var t = parseFloat(el.style.top) || 0;
    var w = Math.max(el.offsetWidth || 0, 1);
    var h = Math.max(el.offsetHeight || 0, 1);
    var margin = 24;
    var top = this.chromeTop() + 16;
    var availW = this.container.clientWidth - 2 * margin;
    var availH = this.container.clientHeight - top - this.chromeBottom();
    if (availW <= 0 || availH <= 0) return false;
    var s = Math.min(availW / w, availH / h);
    var lo = Math.max(READABLE_SCALE, this.minScaleNow());
    var hi = Math.min(1.5, this.options.maxScale);
    s = Math.min(Math.max(s, lo), hi);
    pz.zoom(s);
    pz.pan(margin + Math.max(0, (availW - w * s) / 2) - l * s,
           top + Math.max(0, (availH - h * s) / 2) - t * s);
    this.flashClass(el, 'sv-card-focus');
    return true;
  };

  // Add a class for a moment (a highlight ring); restarts if already shown.
  SideviewEngine.prototype.flashClass = function (el, cls, ms) {
    if (!el) return;
    if (el._svFlashTimer) clearTimeout(el._svFlashTimer);
    el.classList.add(cls);
    el._svFlashTimer = setTimeout(function () {
      el.classList.remove(cls);
      el._svFlashTimer = null;
    }, ms || 1200);
  };

  // Centre the free canvas area on a canvas point, keeping the zoom.
  SideviewEngine.prototype.centreViewOn = function (pt) {
    var pz = this.panzoom;
    if (!pz || !pt || typeof pz.pan !== 'function') return;
    var s = pz.getScale();
    var top = this.chromeTop();
    var cy = (top + this.container.clientHeight - this.chromeBottom()) / 2;
    pz.pan(this.container.clientWidth / 2 - pt.x * s, cy - pt.y * s);
  };

  // ---- minimap ----------------------------------------------------------------
  // A small overview in the bottom-left corner: one rectangle per card plus the
  // visible area. Click or drag to move the view; click a card to zoom to it.

  SideviewEngine.prototype.initMinimap = function () {
    var self = this;
    var mm = this.container.querySelector('.sideview-minimap');
    if (!mm) {
      mm = document.createElement('div');
      mm.className = 'sideview-minimap';
      mm.innerHTML =
        '<button type="button" class="sideview-icon-btn sideview-minimap-toggle" data-action="toggle-minimap"></button>' +
        '<svg class="sideview-minimap-svg" xmlns="http://www.w3.org/2000/svg" preserveAspectRatio="xMidYMid meet" ' +
        'role="img" aria-label="Map of the cards. Click to move the view, click a card to zoom to it."></svg>';
      this.container.appendChild(mm);
    }
    this.minimap = mm;
    this._minimapSvg = mm.querySelector('.sideview-minimap-svg');
    this._minimapSig = '';
    var hidden = false;
    try { hidden = global.localStorage && global.localStorage.getItem('sideview.minimap') === 'hidden'; } catch (e) {}
    this.toggleMinimap(!hidden, true);

    var svg = this._minimapSvg;
    if (!svg || typeof svg.addEventListener !== 'function') return;
    svg.addEventListener('pointerdown', function (e) {
      if (e.button !== 0) return;
      e.preventDefault();
      e.stopPropagation();
      var startX = e.clientX, startY = e.clientY, moved = false;
      var hit = e.target && e.target.closest ? e.target.closest('.sideview-minimap-card') : null;
      self._minimapFrozen = true;
      try { svg.setPointerCapture(e.pointerId); } catch (err) {}
      var move = function (ev) {
        if (!moved && Math.abs(ev.clientX - startX) + Math.abs(ev.clientY - startY) < 4) return;
        moved = true;
        self.centreViewOn(self.minimapPoint(ev));
      };
      var up = function (ev) {
        svg.removeEventListener('pointermove', move);
        svg.removeEventListener('pointerup', up);
        svg.removeEventListener('pointercancel', up);
        self._minimapFrozen = false;
        if (!moved && ev.type === 'pointerup') {
          var card = hit ? self.cards.get(hit.getAttribute('data-card-id')) : null;
          if (card && card.element) self.zoomToCard(card.element);
          else self.centreViewOn(self.minimapPoint(ev));
        }
        self._minimapSig = '';
        self.scheduleConnectorUpdate();
      };
      svg.addEventListener('pointermove', move);
      svg.addEventListener('pointerup', up);
      svg.addEventListener('pointercancel', up);
    });
  };

  SideviewEngine.prototype.toggleMinimap = function (show, initial) {
    var mm = this.minimap;
    if (!mm) return false;
    if (show === undefined) show = mm.classList.contains('is-collapsed');
    mm.classList.toggle('is-collapsed', !show);
    var btn = mm.querySelector('.sideview-minimap-toggle');
    if (btn) {
      var label = show ? 'Hide the minimap (M)' : 'Show the minimap (M)';
      btn.title = label;
      btn.setAttribute('aria-label', label);
      btn.setAttribute('aria-expanded', show ? 'true' : 'false');
      setIcon(btn, show ? 'close' : 'map');
    }
    if (!initial) {
      try { if (global.localStorage) global.localStorage.setItem('sideview.minimap', show ? 'shown' : 'hidden'); } catch (e) {}
    }
    this._minimapSig = '';
    if (show) this.scheduleConnectorUpdate();
    return show;
  };

  // Canvas coordinates of a pointer event over the minimap.
  SideviewEngine.prototype.minimapPoint = function (ev) {
    var svg = this._minimapSvg;
    if (!svg) return null;
    var m = typeof svg.getScreenCTM === 'function' ? svg.getScreenCTM() : null;
    if (m && typeof svg.createSVGPoint === 'function') {
      var pt = svg.createSVGPoint();
      pt.x = ev.clientX;
      pt.y = ev.clientY;
      var c = pt.matrixTransform(m.inverse());
      return { x: c.x, y: c.y };
    }
    return null;
  };

  SideviewEngine.prototype.renderMinimap = function () {
    var mm = this.minimap, svg = this._minimapSvg;
    if (!mm || !svg || this._minimapFrozen) return;
    var rects = [];
    this.cards.forEach(function (card, id) {
      var el = card.element;
      if (!el || el.classList.contains('is-maximized')) return;
      rects.push({
        id: id, name: el.dataset.cardName || card.name || String(id),
        x: parseFloat(el.style.left) || 0, y: parseFloat(el.style.top) || 0,
        w: el.offsetWidth || 0, h: el.offsetHeight || 0
      });
    });
    mm.classList.toggle('is-empty', rects.length === 0);
    if (mm.classList.contains('is-collapsed') || !rects.length || !mm.offsetWidth) return;
    var pz = this.panzoom;
    var s = pz && pz.getScale ? pz.getScale() : 1;
    var p = pz && pz.getPan ? pz.getPan() : { x: 0, y: 0 };
    var vx = -p.x / s, vy = -p.y / s;
    var vw = this.container.clientWidth / s, vh = this.container.clientHeight / s;
    var minX = vx, minY = vy, maxX = vx + vw, maxY = vy + vh;
    rects.forEach(function (r) {
      minX = Math.min(minX, r.x);
      minY = Math.min(minY, r.y);
      maxX = Math.max(maxX, r.x + r.w);
      maxY = Math.max(maxY, r.y + r.h);
    });
    var pad = Math.max(maxX - minX, maxY - minY) * 0.04 + 8;
    var r2 = function (v) { return Math.round(v * 10) / 10; };
    var box = [minX - pad, minY - pad, maxX - minX + 2 * pad, maxY - minY + 2 * pad].map(r2).join(' ');
    var cardsSvg = rects.map(function (r) {
      return '<rect class="sideview-minimap-card" data-card-id="' + escapeHtml(String(r.id)) + '" x="' + r2(r.x) +
        '" y="' + r2(r.y) + '" width="' + r2(r.w) + '" height="' + r2(r.h) + '" vector-effect="non-scaling-stroke">' +
        '<title>' + escapeHtml(r.name) + '</title></rect>';
    }).join('');
    var view = '<rect class="sideview-minimap-view" x="' + r2(vx) + '" y="' + r2(vy) + '" width="' + r2(vw) +
      '" height="' + r2(vh) + '" vector-effect="non-scaling-stroke"/>';
    var sig = box + cardsSvg + view;
    if (sig === this._minimapSig) return;
    this._minimapSig = sig;
    svg.setAttribute('viewBox', box);
    svg.innerHTML = cardsSvg + view;
  };

  // ---- card search (Ctrl+K) -----------------------------------------------------

  // Cards and columns matching `query` (case-insensitive): card names first
  // (prefix matches before others), then columns. An empty query lists cards.
  SideviewEngine.prototype.searchCards = function (query) {
    var q = String(query || '').trim().toLowerCase();
    var out = [];
    this.cards.forEach(function (card, id) {
      var el = card.element;
      if (!el) return;
      var name = el.dataset.cardName || card.name || String(id);
      var dimsEl = el.querySelector('.sideview-card-header .sideview-badge-dims');
      var dims = dimsEl ? dimsEl.textContent.trim() : '';
      var lname = name.toLowerCase();
      var at = q ? lname.indexOf(q) : 0;
      if (at >= 0) out.push({ id: id, el: el, name: name, dims: dims, col: null, rank: at === 0 ? 0 : 1 });
      else if (q && card.cdisc &&
        [card.cdisc.domain, card.cdisc.label].some(function (t) { return t && String(t).toLowerCase().indexOf(q) >= 0; })) {
        // the domain code or the dataset label (not a name prefix)
        out.push({ id: id, el: el, name: name, dims: dims, col: null, rank: 1 });
      }
      if (!q) return;
      var ths = el.querySelectorAll('thead th[data-col-name]');
      var seen = {};
      for (var i = 0; i < ths.length; i++) {
        var col = ths[i].dataset.colName;
        if (seen[col]) continue;
        seen[col] = true;
        var ca = col.toLowerCase().indexOf(q);
        if (ca >= 0) out.push({ id: id, el: el, name: name, dims: dims, col: col, rank: ca === 0 ? 2 : 3 });
      }
    });
    out.sort(function (a, b) { return a.rank - b.rank; });
    return out.slice(0, 50);
  };

  var searchSeq = 0;

  SideviewEngine.prototype.toggleSearch = function (show) {
    var self = this;
    var existing = this.container.querySelector('.sideview-search-scrim');
    if (show === undefined) show = !existing;
    if (!show) {
      if (existing) {
        existing.parentNode.removeChild(existing);
        var back = this._searchReturnFocus;
        this._searchReturnFocus = null;
        this.returnFocus(back);
      }
      return false;
    }
    if (existing) {
      var inp = existing.querySelector('.sideview-search-input');
      if (inp) inp.focus();
      return true;
    }
    if (this.closeActivePopover) this.closeActivePopover();
    this.toggleShortcuts(false);
    if (this.access) this.access.cancelConnect();
    this._searchReturnFocus = document.activeElement;
    var n = ++searchSeq;
    var listId = 'sv-search-list-' + n;
    var scrim = document.createElement('div');
    scrim.className = 'sideview-search-scrim';
    scrim.innerHTML =
      '<div class="sideview-search" role="dialog" aria-modal="true" aria-label="Find a card or column">' +
      '<div class="sideview-search-field">' + icon('search') +
      '<input type="text" class="sideview-search-input" role="combobox" aria-expanded="true" ' +
      'aria-autocomplete="list" aria-controls="' + listId + '" autocomplete="off" spellcheck="false" ' +
      'placeholder="Find a card or column" aria-label="Find a card or column"></div>' +
      '<ul class="sideview-search-list" id="' + listId + '" role="listbox" aria-label="Matches"></ul>' +
      '<div class="sideview-search-hint"><kbd>Enter</kbd> go to <kbd>Esc</kbd> close</div></div>';
    this.container.appendChild(scrim);
    var input = scrim.querySelector('.sideview-search-input');
    var list = scrim.querySelector('.sideview-search-list');
    var items = [], sel = 0;
    var mark = function () {
      var lis = list.querySelectorAll('[role="option"]');
      for (var i = 0; i < lis.length; i++) lis[i].setAttribute('aria-selected', i === sel ? 'true' : 'false');
      var cur = lis[sel];
      if (cur) {
        input.setAttribute('aria-activedescendant', cur.id);
        // Keep the selection visible inside the list only (no page scroll).
        if (cur.offsetTop < list.scrollTop) list.scrollTop = cur.offsetTop;
        else if (cur.offsetTop + cur.offsetHeight > list.scrollTop + list.clientHeight) {
          list.scrollTop = cur.offsetTop + cur.offsetHeight - list.clientHeight;
        }
      } else input.removeAttribute('aria-activedescendant');
    };
    var render = function () {
      items = self.searchCards(input.value);
      sel = 0;
      if (!items.length) {
        list.innerHTML = '<li class="sideview-search-empty" role="presentation">No card or column matches</li>';
      } else {
        list.innerHTML = items.map(function (it, i) {
          return '<li role="option" id="sv-search-opt-' + n + '-' + i + '" data-index="' + i + '">' +
            '<span class="sideview-search-name">' + escapeHtml(it.name) + '</span>' +
            (it.col ? '<span class="sideview-search-col">' + escapeHtml(it.col) + '</span>' : '') +
            (it.dims ? '<span class="sideview-search-meta">' + escapeHtml(it.dims) + '</span>' : '') + '</li>';
        }).join('');
      }
      mark();
    };
    var choose = function (i) {
      var it = items[i];
      if (!it) return;
      self.toggleSearch(false);
      self.goToSearchResult(it);
    };
    input.addEventListener('input', render);
    input.addEventListener('keydown', function (e) {
      if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
        e.preventDefault();
        if (items.length) sel = (sel + (e.key === 'ArrowDown' ? 1 : items.length - 1)) % items.length;
        mark();
      } else if (e.key === 'Enter') {
        e.preventDefault();
        choose(sel);
      } else if (e.key === 'Escape') {
        e.preventDefault();
        e.stopPropagation();
        self.toggleSearch(false);
      } else if (e.key === 'Tab') {
        e.preventDefault();
      }
    });
    // Keep focus in the input while an option is clicked.
    list.addEventListener('mousedown', function (e) { e.preventDefault(); });
    list.addEventListener('click', function (e) {
      var li = e.target.closest('[role="option"]');
      if (li) choose(parseInt(li.getAttribute('data-index'), 10));
    });
    scrim.addEventListener('click', function (e) {
      if (e.target === scrim) self.toggleSearch(false);
    });
    render();
    try { input.focus({ preventScroll: true }); } catch (e) { input.focus(); }
    return true;
  };

  // Zoom to a search result; for a column, scroll it into the card and flash it.
  SideviewEngine.prototype.goToSearchResult = function (it) {
    var el = it && it.el;
    if (!el) return;
    if (el.classList.contains('is-minimized')) {
      var minBtn = el.querySelector('[data-action="minimize-card"]');
      if (minBtn) this.toggleMinimizeCard(el, minBtn);
    }
    this.zoomToCard(el);
    if (!it.col) return;
    var th = el.querySelector('thead th[data-col-name="' + cssEscape(it.col) + '"]');
    var body = el.querySelector('.sideview-card-body');
    if (!th) return;
    if (body) {
      var s = this.panzoom ? this.panzoom.getScale() : 1;
      var x = (th.getBoundingClientRect().left - body.getBoundingClientRect().left) / s + body.scrollLeft;
      body.scrollLeft = Math.max(0, x - (body.clientWidth - th.offsetWidth) / 2);
    }
    this.flashClass(th, 'sv-col-focus', 1600);
    this.scheduleConnectorUpdate();
  };

  SideviewEngine.prototype.destroy = function () {
    this.unregisterEngine();
    this._annDestroyed = true;
    if (this._annTimer) { clearTimeout(this._annTimer); this._annTimer = null; }
    if (this._annRepTimer) { clearTimeout(this._annRepTimer); this._annRepTimer = null; }
    this._annQueue = [];
    this.container.querySelectorAll('.sideview-announcer, .sideview-announcer-alert').forEach(function (n) { n.remove(); });
    if (this._snapshotTimer) { clearTimeout(this._snapshotTimer); this._snapshotTimer = null; }
    if (this._reconTimer) { clearTimeout(this._reconTimer); this._reconTimer = null; }
    if (this._deriveSkipTimer) { clearTimeout(this._deriveSkipTimer); this._deriveSkipTimer = null; }
    if (this._derivePendTimer) { clearInterval(this._derivePendTimer); this._derivePendTimer = null; }
    if (this._cardResizeObserver) { this._cardResizeObserver.disconnect(); this._cardResizeObserver = null; }
    this._globalListeners.forEach(function (l) {
      try { l[0].removeEventListener(l[1], l[2], l[3]); } catch (e) {}
    });
    this._globalListeners = [];
    if (this.access) { try { this.access.destroy(); } catch (e) {} this.access = null; }
    this._accessSubs = [];
    if (this.svg) {
      var mdefs = this.svg.querySelector('defs.sideview-marker-defs');
      if (mdefs && mdefs.parentNode) mdefs.parentNode.removeChild(mdefs);
    }
    if (this._resizeObserver) { this._resizeObserver.disconnect(); this._resizeObserver = null; }
    if (this.panzoom && this.panzoom.destroy) this.panzoom.destroy();
    this.cards.forEach(function (card) {
      if (card.virtualTable && card.virtualTable.destroy) card.virtualTable.destroy();
    });
    this.closeActivePopover();
    if (this.listView) { try { this.listView.destroy(); } catch (e) {} this.listView = null; }
    var dialogs = this.container.querySelectorAll('.sideview-shortcuts-scrim, .sideview-search-scrim');
    for (var di = 0; di < dialogs.length; di++) {
      if (dialogs[di].parentNode) dialogs[di].parentNode.removeChild(dialogs[di]);
    }
    if (lastActiveEngine === this) lastActiveEngine = null;
    if (this.container._sideviewInstance === this) this.container._sideviewInstance = null;
    this._destroyed = true;
  };

  // ---- theme ------------------------------------------------------------------
  // 'auto' follows prefers-color-scheme in CSS; 'light'/'dark' are explicit.
  // The R side may resolve 'auto' from the RStudio editor theme first.
  var THEMES = ['auto', 'light', 'dark'];

  SideviewEngine.prototype.applyTheme = function (mode) {
    if (THEMES.indexOf(mode) < 0) mode = 'auto';
    var cl = this.container.classList;
    THEMES.forEach(function (t) { cl.remove('sv-theme-' + t); });
    cl.add('sv-theme-' + mode);
    this.theme = mode;
    var btn = this.container.querySelector('[data-action="toggle-theme"]');
    if (btn) {
      var dark = this.isDarkTheme();
      setIcon(btn, dark ? 'sun' : 'moon');
      btn.title = dark ? 'Switch to light theme (T)' : 'Switch to dark theme (T)';
      btn.setAttribute('aria-label', btn.title);
    }
    return mode;
  };

  SideviewEngine.prototype.isDarkTheme = function () {
    if (this.theme === 'dark') return true;
    if (this.theme === 'light') return false;
    return !!(global.matchMedia && global.matchMedia('(prefers-color-scheme: dark)').matches);
  };

  SideviewEngine.prototype.toggleTheme = function () {
    return this.applyTheme(this.isDarkTheme() ? 'light' : 'dark');
  };

  // Token overrides, e.g. {primary: '#0d6efd'} -> --sv-primary. Only --sv-*
  // names are accepted, so options can never set arbitrary inline styles.
  SideviewEngine.prototype.applyThemeVars = function (vars) {
    if (!vars || typeof vars !== 'object') return;
    var style = this.container.style;
    Object.keys(vars).forEach(function (key) {
      var name = key.indexOf('--sv-') === 0 ? key : '--sv-' + key;
      var val = vars[key];
      if (/^--sv-[a-z0-9-]+$/.test(name) && typeof val === 'string' && !/[;{}<>]/.test(val)) {
        style.setProperty(name, val);
      }
    });
  };

  // Theme and keyboard-help buttons are added here (not in the R/JS toolbar
  // markup) so the gadget and the widget always get the same controls.
  SideviewEngine.prototype.ensureToolbarExtras = function () {
    var tb = this.container.querySelector('.sideview-toolbar');
    if (!tb) return;
    var after = tb.querySelector('[data-action="toggle-fullscreen"]');
    var add = function (action, name, label) {
      var b = tb.querySelector('[data-action="' + action + '"]');
      if (!b) {
        b = document.createElement('button');
        b.type = 'button';
        b.className = 'sideview-btn sideview-btn-icon';
        b.dataset.action = action;
        b.title = label;
        b.setAttribute('aria-label', label);
        b.innerHTML = icon(name);
        if (after && after.parentNode === tb) tb.insertBefore(b, after.nextSibling);
        else tb.appendChild(b);
      }
      after = b;
      return b;
    };
    add('open-search', 'search', 'Find a card or column (Ctrl+K)');
    add('save-workspace', 'save', 'Save workspace (cards, joins, pipeline)');
    add('open-workspace', 'folderOpen', 'Open a saved workspace');
    add('toggle-theme', 'moon', 'Switch to dark theme (T)');
    add('show-shortcuts', 'keyboard', 'Keyboard shortcuts (?)');
    // The view toggle keeps one name; aria-pressed says whether the list is showing.
    var vt = add('toggle-view', 'list', 'List view');
    vt.setAttribute('data-sv-view-toggle', '');
    vt.setAttribute('aria-pressed', this.view === 'list' ? 'true' : 'false');
    vt.title = 'List view: the tables as text, for keyboard and screen-reader use';
    // Hide suggestions / Show keys: a text button, shown only when it has something to do.
    if (!tb.querySelector('[data-action="toggle-suggestions"]')) {
      var sb = document.createElement('button');
      sb.type = 'button';
      sb.className = 'sideview-btn sideview-suggest-toggle';
      sb.setAttribute('data-action', 'toggle-suggestions');
      sb.hidden = true;
      var drawerBtn = tb.querySelector('[data-action="toggle-drawer"]');
      if (drawerBtn && drawerBtn.parentNode === tb) tb.insertBefore(sb, drawerBtn);
      else tb.appendChild(sb);
    }
  };

  // Keys in the shortcut list. Kept in sync with the keydown handlers.
  var SHORTCUTS = [
    [['F'], 'Fit all cards in view'],
    [['0'], 'Reset zoom to 100%'],
    [['+', '-'], 'Zoom in / out'],
    [['Ctrl+K'], 'Find a card or column'],
    [['Double-click a card title'], 'Zoom to that card'],
    [['M'], 'Show or hide the minimap'],
    [['L'], 'Show or hide variable labels'],
    [['D'], 'Show or hide the drawer'],
    [['T'], 'Switch light / dark theme'],
    [['/'], 'Type an AI prompt'],
    [['Ctrl+Z', 'Ctrl+Y'], 'Undo / redo a pipeline step'],
    [['Ctrl+Enter'], 'Add the step in a builder tab, or apply a date rule'],
    [['Esc'], 'Cancel a connection, close a popover, or restore a card, or hide suggested joins'],
    [['?'], 'Show or hide this list']
  ];

  // Keys of the Accessible canvas, listed only while the switch is on. Kept in sync with sv-access.js.
  var ACCESS_SHORTCUTS = [
    [['Arrows'], 'On a card: move it 20 px'],
    [['Shift+Arrows'], 'On a card: move it 100 px'],
    [['Alt+Arrows'], 'On a card or column: focus the nearest card in that direction'],
    [['Enter'], 'On a card: focus its first column header. While connecting: join to the focused column'],
    [['Left', 'Right'], 'On a column header: previous / next column'],
    [['Esc'], 'On a column header: back to the card, or cancel connecting'],
    [['C'], 'On a column header: start connecting from it'],
    [['Delete'], 'On a column header: remove its join (several: choose from a menu)'],
    [['J'], 'On a column header: focus the column it is joined to'],
    [['PageUp', 'PageDown', 'Home', 'End'], 'On a card: scroll its table']
  ];

  function accessKeysHtml() {
    return '<h3 class="sideview-shortcuts-sub" data-sv-access-keys-head>Accessible canvas keys</h3><dl data-sv-access-keys>' +
      ACCESS_SHORTCUTS.map(function (row) {
        return '<dt>' + row[0].map(function (k) { return '<kbd>' + escapeHtml(k) + '</kbd>'; }).join(' / ') +
          '</dt><dd>' + escapeHtml(row[1]) + '</dd>';
      }).join('') + '</dl>';
  }

  // Show the access key list in an open ? dialog only while the switch is on.
  SideviewEngine.prototype.renderAccessKeys = function () {
    var slot = this.container.querySelector('[data-sv-access-keys-slot]');
    if (slot) slot.innerHTML = this.accessOn() ? accessKeysHtml() : '';
  };

  var shortcutsSeq = 0;

  // WCAG 2.1.4: single-key shortcuts can be turned off. Order: the stored choice, then the
  // R default (data-sv-shortcuts="false" / options.shortcuts === false), then the view
  // (off in the list view, on otherwise). A blocked localStorage counts as no stored value;
  // the choice is then kept for the session in memory.
  var SHORTCUTS_KEY = 'sideview.shortcuts';

  SideviewEngine.prototype.shortcutsOn = function () {
    var stored = null;
    try { stored = global.localStorage.getItem(SHORTCUTS_KEY); } catch (e) { stored = null; }
    if (stored === 'on') return true;
    if (stored === 'off') return false;
    if (this._shortcutsMem === true || this._shortcutsMem === false) return this._shortcutsMem;
    var attr = this.container.getAttribute ? this.container.getAttribute('data-sv-shortcuts') : null;
    if (attr === 'false' || this.options.shortcuts === false) return false;
    return this.view !== 'list';
  };

  SideviewEngine.prototype.setShortcuts = function (on) {
    on = !!on;
    this._shortcutsMem = on;
    try { global.localStorage.setItem(SHORTCUTS_KEY, on ? 'on' : 'off'); } catch (e) {}
    var sw = this.container.querySelectorAll('[data-sv-shortcuts-switch]');
    for (var i = 0; i < sw.length; i++) sw[i].setAttribute('aria-checked', on ? 'true' : 'false');
    this.announce(on ? 'Keyboard shortcuts on.' : 'Keyboard shortcuts off.');
    return on;
  };

  // The Accessible canvas switch. Resolved once, when the engine is built (resolveAccess): the stored
  // choice, then this engine's memory (a blocked localStorage), then the R default
  // (data-sv-access="true" / options.access === true), else off. There is no view fallback.
  // Only setAccess() changes it afterwards, so another canvas on the page that changes the stored
  // choice changes this one on its next load, never half-way (class, zoom floor and keys stay together).
  var ACCESS_KEY = 'sideview.access';

  function resolveAccess(engine) {
    var stored = null;
    try { stored = global.localStorage.getItem(ACCESS_KEY); } catch (e) { stored = null; }
    if (stored === 'on') return true;
    if (stored === 'off') return false;
    if (engine._accessMem === true || engine._accessMem === false) return engine._accessMem;
    var attr = engine.container.getAttribute ? engine.container.getAttribute('data-sv-access') : null;
    return attr === 'true' || engine.options.access === true;
  }

  SideviewEngine.prototype.accessOn = function () {
    if (this._access !== true && this._access !== false) this._access = resolveAccess(this);
    return this._access;
  };

  SideviewEngine.prototype.setAccess = function (on) {
    on = !!on;
    this._accessMem = on;
    this._access = on;
    try { global.localStorage.setItem(ACCESS_KEY, on ? 'on' : 'off'); } catch (e) {}
    // The focused card's centre before the larger text resizes it: the zoom floor keeps it there.
    var fc0 = on ? this.focusedCard() : null;
    var r0 = fc0 ? fc0.getBoundingClientRect() : null;
    this._accessAnchor = r0 ? { card: fc0, x: r0.left + r0.width / 2, y: r0.top + r0.height / 2 } : null;
    if (this.container.classList) this.container.classList.toggle('sv-access', on);
    var arranged = this.accessLayout(on);
    var sw = this.container.querySelectorAll('[data-sv-access-switch]');
    for (var i = 0; i < sw.length; i++) sw[i].setAttribute('aria-checked', on ? 'true' : 'false');
    this.announce(on ? 'Accessible canvas on.' + (arranged ? ' Cards were arranged so they do not overlap.' : '') : 'Accessible canvas off.');
    this.renderAccessKeys();
    var subs = this._accessSubs.slice();
    for (var j = 0; j < subs.length; j++) {
      try { subs[j](on); } catch (e) {}
    }
    return on;
  };

  // The larger cards of the Accessible canvas can overlap at their saved positions. Switching on, if any two
  // overlap, the old positions are kept and the cards are arranged; switching off puts back every card the user
  // has not moved since, so the default layout returns exactly.
  SideviewEngine.prototype.accessLayout = function (on) {
    var self = this;
    if (on) {
      var els = [];
      this.cards.forEach(function (meta) {
        var el = meta.element;
        if (el && !el.classList.contains('is-maximized') && !el.classList.contains('is-minimized')) els.push(meta);
      });
      var box = function (m) {
        var x = parseFloat(m.element.style.left) || 0, y = parseFloat(m.element.style.top) || 0;
        return { x: x, y: y, r: x + m.element.offsetWidth, b: y + m.element.offsetHeight };
      };
      var overlap = false;
      for (var i = 0; i < els.length && !overlap; i++) {
        var a = box(els[i]);
        for (var j = i + 1; j < els.length; j++) {
          var c = box(els[j]);
          if (a.x < c.r && c.x < a.r && a.y < c.b && c.y < a.b) { overlap = true; break; }
        }
      }
      if (!overlap) { this._preAccessLayout = null; return false; }
      var saved = [];
      this.cards.forEach(function (meta) {
        var el = meta.element;
        if (el) saved.push({ meta: meta, x: parseFloat(el.style.left) || 0, y: parseFloat(el.style.top) || 0 });
      });
      this.arrangeCards(false);
      saved.forEach(function (s) {
        s.nx = parseFloat(s.meta.element.style.left) || 0;
        s.ny = parseFloat(s.meta.element.style.top) || 0;
      });
      this._preAccessLayout = saved;
      return true;
    } else if (this._preAccessLayout) {
      this._preAccessLayout.forEach(function (s) {
        var el = s.meta.element;
        if (!el || !el.isConnected) return;
        var x = parseFloat(el.style.left) || 0, y = parseFloat(el.style.top) || 0;
        if (Math.abs(x - s.nx) > 0.5 || Math.abs(y - s.ny) > 0.5) return; // the user moved it
        el.style.left = s.x + 'px';
        el.style.top = s.y + 'px';
        s.meta.x = s.x;
        s.meta.y = s.y;
      });
      this._preAccessLayout = null;
      this.scheduleConnectorUpdate();
    }
    return false;
  };

  // Subscribe to switch changes; fn(on) runs after the class has changed. Returns an unsubscribe function.
  SideviewEngine.prototype.onAccessChange = function (fn) {
    var subs = this._accessSubs;
    subs.push(fn);
    return function () {
      var i = subs.indexOf(fn);
      if (i >= 0) subs.splice(i, 1);
    };
  };

  // The zoom floor: 1.0 with the Accessible canvas on, else the normal option.
  var ACCESS_MIN_SCALE = 1;
  SideviewEngine.prototype.minScaleNow = function () {
    return this.accessOn() ? Math.max(ACCESS_MIN_SCALE, this.options.minScale) : this.options.minScale;
  };

  // The card holding keyboard focus, else null.
  SideviewEngine.prototype.focusedCard = function () {
    var a = global.document && global.document.activeElement;
    var c = a && a.closest ? a.closest('.sideview-card') : null;
    return c && this.container.contains(c) ? c : null;
  };

  // Apply the zoom floor to the live panzoom (on: raise the scale around the focused card or the view
  // centre; off: only lower the limit, the zoom stays).
  SideviewEngine.prototype.applyZoomFloor = function (on) {
    var pz = this.panzoom;
    if (!pz || typeof pz.setMinScale !== 'function') return;
    if (!on) { pz.setMinScale(this.options.minScale); return; }
    var fc = this.focusedCard();
    var r = (fc || this.container).getBoundingClientRect();
    var s0 = pz.getScale ? pz.getScale() : null;
    pz.setMinScale(this.minScaleNow(), { clientX: r.left + r.width / 2, clientY: r.top + r.height / 2 });
    // The card grew with the switch (CSS): put its centre back where it was before the switch.
    var a = this._accessAnchor;
    this._accessAnchor = null;
    if (fc && a && a.card === fc && s0 !== null && pz.getScale() !== s0 && pz.getPan && pz.pan) {
      var r1 = fc.getBoundingClientRect(), p = pz.getPan();
      pz.pan(p.x + a.x - (r1.left + r1.width / 2), p.y + a.y - (r1.top + r1.height / 2));
    }
  };

  // Focus goes back to `back` after a dialog closes, unless it has left the canvas or lost its tab
  // stop while the dialog was open (switch turned off): then, or if focus does not land, the canvas.
  SideviewEngine.prototype.returnFocus = function (back) {
    var c = this.container;
    if (back && back !== c && back.focus && c.contains(back) && canTakeFocus(back)) {
      back.focus();
      if (document.activeElement === back) return;
    }
    try { c.focus({ preventScroll: true }); } catch (e) {}
  };

  SideviewEngine.prototype.toggleShortcuts = function (show) {
    var self = this;
    var existing = this.container.querySelector('.sideview-shortcuts-scrim');
    if (show === undefined) show = !existing;
    if (!show) {
      if (existing) {
        existing.parentNode.removeChild(existing);
        var back = this._shortcutsReturnFocus;
        this._shortcutsReturnFocus = null;
        this.returnFocus(back);
      }
      return false;
    }
    if (existing) return true;
    if (this.access) this.access.cancelConnect();
    this._shortcutsReturnFocus = document.activeElement;
    var id = 'sv-shortcuts-title-' + (++shortcutsSeq);
    var rows = SHORTCUTS.map(function (row) {
      return '<dt>' + row[0].map(function (k) { return '<kbd>' + escapeHtml(k) + '</kbd>'; }).join(' / ') +
        '</dt><dd>' + escapeHtml(row[1]) + '</dd>';
    }).join('');
    var scrim = document.createElement('div');
    scrim.className = 'sideview-shortcuts-scrim';
    scrim.innerHTML =
      '<div class="sideview-shortcuts" role="dialog" aria-modal="true" aria-labelledby="' + id + '" tabindex="-1">' +
      '<div class="sideview-shortcuts-head"><span id="' + id + '">Keyboard shortcuts</span>' +
      '<button type="button" class="sideview-icon-btn" data-action="close-shortcuts" aria-label="Close shortcuts">' +
      icon('close') + '</button></div>' +
      '<button type="button" class="sideview-shortcuts-switch" role="switch" data-sv-shortcuts-switch aria-checked="' +
      (this.shortcutsOn() ? 'true' : 'false') + '"><span class="sideview-shortcuts-switch-track" aria-hidden="true"></span>' +
      '<span>Keyboard shortcuts</span></button>' +
      '<button type="button" class="sideview-shortcuts-switch" role="switch" data-sv-access-switch aria-checked="' +
      (this.accessOn() ? 'true' : 'false') + '"><span class="sideview-shortcuts-switch-track" aria-hidden="true"></span>' +
      '<span>Accessible canvas</span></button>' +
      '<dl>' + rows + '</dl><div data-sv-access-keys-slot></div></div>';
    var sw = scrim.querySelector('[data-sv-shortcuts-switch]');
    sw.addEventListener('click', function () { self.setShortcuts(!self.shortcutsOn()); });
    var asw = scrim.querySelector('[data-sv-access-switch]');
    asw.addEventListener('click', function () { self.setAccess(!self.accessOn()); });
    scrim.addEventListener('click', function (e) {
      if (e.target === scrim) self.toggleShortcuts(false);
    });
    this.container.appendChild(scrim);
    this.renderAccessKeys();
    var dialog = scrim.querySelector('.sideview-shortcuts');
    try { dialog.focus({ preventScroll: true }); } catch (e) { dialog.focus(); }
    return true;
  };

  // The engine reacts to single keys when focus is inside its container, or,
  // for the full-page gadget, when nothing else on the page has focus.
  SideviewEngine.prototype.ownsKeyboard = function () {
    var active = document.activeElement;
    if (active && active !== document.body && this.container.contains(active)) return true;
    if (this.options.mode === 'embedded') return false;
    return !active || active === document.body || active === document.documentElement;
  };

  function isTypingTarget(el) {
    if (!el || !el.tagName) return false;
    var tag = el.tagName.toLowerCase();
    if (tag === 'textarea' || tag === 'select' || el.isContentEditable) return true;
    if (tag !== 'input') return false;
    var type = String(el.type || 'text').toLowerCase();
    return ['button', 'checkbox', 'radio', 'range', 'color', 'submit', 'reset'].indexOf(type) < 0;
  }

  // For sv-access.js: whether keys typed at `el` are text, not commands.
  SideviewEngine.prototype.isTypingTarget = function (el) { return isTypingTarget(el); };

  // ---- card window controls -------------------------------------------------

  // Freeze a card's natural size inline after first layout so that resizing it
  // (CSS resize: both) grows the body rather than fighting max-height.
  SideviewEngine.prototype.freezeCardSize = function (card) {
    if (!card || card.classList.contains('sv-sized') || card.classList.contains('is-maximized') ||
        card.classList.contains('is-minimized')) return;
    var w = card.offsetWidth;
    var h = card.offsetHeight;
    if (!w || !h) return; // not laid out yet (hidden tab); retried on resize
    if (!card.style.width) card.style.width = w + 'px';
    if (!card.style.height) card.style.height = h + 'px';
    card.classList.add('sv-sized');
  };

  // The frozen size is always the default canvas's size: with the Accessible canvas on, cards are
  // measured without it (one reflow), so switching it off gives back the default layout.
  SideviewEngine.prototype.freezeAllCardSizes = function () {
    var self = this;
    var pending = false;
    this.cards.forEach(function (meta) {
      var c = meta.element;
      if (c && !c.classList.contains('sv-sized') && !c.classList.contains('is-maximized') &&
          !c.classList.contains('is-minimized')) pending = true;
    });
    if (!pending) return;
    var cl = this.container.classList;
    var access = !!(cl && cl.contains('sv-access'));
    if (access) cl.remove('sv-access');
    this.cards.forEach(function (meta) { self.freezeCardSize(meta.element); });
    if (access) cl.add('sv-access');
  };

  // The bottom-right corner (16 CSS px, scaled with the canvas) is the CSS resize handle.
  var RESIZE_CORNER = 16;

  SideviewEngine.prototype.beginCardResize = function (card, e) {
    var r = card.getBoundingClientRect();
    var zone = RESIZE_CORNER * (this.panzoom && this.panzoom.getScale ? this.panzoom.getScale() : 1);
    if (e.clientX < r.right - zone || e.clientY < r.bottom - zone || e.clientX > r.right || e.clientY > r.bottom) return;
    var start = {
      card: card, w: card.offsetWidth, h: card.offsetHeight,
      styleW: card.style.width, styleH: card.style.height, sized: card.classList.contains('sv-sized')
    };
    // With the switch on an auto-sized card is width/height: auto; the drag starts from the size shown.
    if (this.accessOn()) {
      card.style.width = start.w + 'px';
      card.style.height = start.h + 'px';
      card.classList.add('sv-sized');
      card.setAttribute('data-sv-user-sized', 'pending');
    }
    this._cardResize = start;
  };

  SideviewEngine.prototype.endCardResize = function () {
    var s = this._cardResize;
    if (!s) return;
    this._cardResize = null;
    var card = s.card;
    if (card.offsetWidth !== s.w || card.offsetHeight !== s.h) {
      card.setAttribute('data-sv-user-sized', 'true');
      card.classList.add('sv-sized');
      this.scheduleConnectorUpdate();
      return;
    }
    if (card.getAttribute('data-sv-user-sized') === 'pending') {
      card.style.width = s.styleW;
      card.style.height = s.styleH;
      if (!s.sized) card.classList.remove('sv-sized');
      card.removeAttribute('data-sv-user-sized');
    }
  };

  // Row height of the card tables: taller rows for the 16 px text of the Accessible canvas.
  var ROW_HEIGHT = 28;
  var ACCESS_ROW_HEIGHT = 36;
  SideviewEngine.prototype.rowHeightNow = function () {
    return this.accessOn() ? ACCESS_ROW_HEIGHT : ROW_HEIGHT;
  };

  // The switch flipped: the CSS has already changed; re-render the tables at the new row
  // height and move the splines to the ports' new places.
  SideviewEngine.prototype.applyAccessLayout = function (on) {
    var h = on ? ACCESS_ROW_HEIGHT : ROW_HEIGHT;
    var tables = this.container.querySelectorAll('table');
    for (var i = 0; i < tables.length; i++) {
      var vt = tables[i]._virtualTable;
      if (vt && vt.setRowHeight) vt.setRowHeight(h);
    }
    this.scheduleConnectorUpdate();
  };

  SideviewEngine.prototype.toggleMinimizeCard = function (card, btn) {
    var minimized = !card.classList.contains('is-minimized');
    card.classList.toggle('is-minimized', minimized);
    if (minimized) {
      // Remember an explicit height (from resize) so restore brings it back.
      card._svRestoreHeight = card.style.height || '';
      card.style.height = '';
    } else if (card._svRestoreHeight) {
      card.style.height = card._svRestoreHeight;
    }
    if (btn) {
      btn.title = minimized ? 'Expand card' : 'Collapse card';
      btn.setAttribute('aria-label', btn.title);
      btn.setAttribute('aria-pressed', minimized ? 'true' : 'false');
      setIcon(btn, minimized ? 'plus' : 'minus');
    }
    if (!minimized && card._virtualTable && card._virtualTable.render) card._virtualTable.render();
    this.scheduleConnectorUpdate();
    this.scheduleSnapshot();
  };

  // Maximize moves the card out of the transformed viewport into the overlay
  // layer (position: fixed inside a CSS transform is relative to the transform,
  // which made maximized cards ~10000px wide and off-screen).
  SideviewEngine.prototype.toggleMaximizeCard = function (card, btn) {
    var self = this;
    var isMax = card.classList.contains('is-maximized');
    if (!isMax) {
      if (card.classList.contains('is-minimized')) this.toggleMinimizeCard(card, null);
      card._svRestore = {
        parent: card.parentNode,
        next: card.nextSibling,
        style: { width: card.style.width, height: card.style.height }
      };
      card.style.width = '';
      card.style.height = '';
      if (this.overlay) this.overlay.appendChild(card);
      card.classList.add('is-maximized');
      if (this.overlay) this.overlay.classList.add('has-maximized');
    } else {
      var restore = card._svRestore || {};
      card.classList.remove('is-maximized');
      if (restore.parent) restore.parent.insertBefore(card, restore.next && restore.next.parentNode === restore.parent ? restore.next : null);
      if (restore.style) {
        card.style.width = restore.style.width || '';
        card.style.height = restore.style.height || '';
      }
      card._svRestore = null;
      if (this.overlay && !this.overlay.querySelector('.is-maximized')) this.overlay.classList.remove('has-maximized');
    }
    if (btn) {
      btn.title = !isMax ? 'Restore card' : 'Maximize card';
      btn.setAttribute('aria-label', btn.title);
      btn.setAttribute('aria-pressed', !isMax ? 'true' : 'false');
      setIcon(btn, !isMax ? 'restore' : 'maximize');
    }
    if (card._virtualTable && card._virtualTable.render) card._virtualTable.render();
    this.scheduleConnectorUpdate();
    setTimeout(function () { self.scheduleConnectorUpdate(); }, 50);
  };

  SideviewEngine.prototype.isNativeFullscreen = function () {
    return !!(document.fullscreenElement || document.webkitFullscreenElement ||
      document.mozFullScreenElement || document.msFullscreenElement);
  };

  // Native fullscreen on the container; when the browser refuses (e.g. inside
  // the RStudio Viewer iframe) fall back to a CSS "pseudo-fullscreen".
  SideviewEngine.prototype.toggleFullscreen = function (btn) {
    var self = this;
    var container = this.container;
    var setActive = function (on) {
      if (btn) btn.classList.toggle('active', on);
      self.scheduleConnectorUpdate();
      setTimeout(function () { self.scheduleConnectorUpdate(); }, 150);
    };
    var pseudoOn = container.classList.contains('sv-pseudo-fullscreen');

    if (pseudoOn) {
      container.classList.remove('sv-pseudo-fullscreen');
      setActive(false);
      return;
    }
    if (this.isNativeFullscreen()) {
      var exit = document.exitFullscreen || document.webkitExitFullscreen || document.mozCancelFullScreen || document.msExitFullscreen;
      if (exit) {
        try {
          var ep = exit.call(document);
          if (ep && ep.catch) ep.catch(function () {});
        } catch (err) {}
      }
      setActive(false);
      return;
    }

    var fallback = function () {
      container.classList.add('sv-pseudo-fullscreen');
      setActive(true);
    };
    var req = container.requestFullscreen || container.webkitRequestFullscreen ||
      container.mozRequestFullScreen || container.msRequestFullscreen;
    var enabled = document.fullscreenEnabled !== false && document.webkitFullscreenEnabled !== false;
    if (!req || !enabled) { fallback(); return; }
    try {
      var p = req.call(container);
      if (p && typeof p.then === 'function') {
        p.then(function () { setActive(true); }, fallback);
      } else {
        setActive(true);
      }
    } catch (err) {
      fallback();
    }
  };

  SideviewEngine.prototype.initDOM = function () {
    var self = this;

    // Ensure container has class
    if (!this.container.classList.contains('sideview-container')) {
      this.container.classList.add('sideview-container');
    }

    // Viewport and Canvas
    this.canvas = this.container.querySelector('.sideview-canvas');
    if (!this.canvas) {
      this.canvas = document.createElement('div');
      this.canvas.className = 'sideview-canvas';
      this.container.appendChild(this.canvas);
    }

    this.viewport = this.canvas.querySelector('.sideview-viewport');
    if (!this.viewport) {
      this.viewport = document.createElement('div');
      this.viewport.className = 'sideview-viewport';
      this.canvas.appendChild(this.viewport);
    }

    // SVG Connector overlay
    this.svg = this.viewport.querySelector('.sideview-connector-svg');
    if (!this.svg) {
      this.svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
      this.svg.setAttribute('class', 'sideview-connector-svg');
      this.svg.setAttribute('width', '100%');
      this.svg.setAttribute('height', '100%');
      this.viewport.appendChild(this.svg);
    }
    this.ensureMarkerDefs();
    // Invisible, wider copies of the splines sit below the cards so a spline
    // crossing a card never steals clicks from the card's own controls.
    this.hitSvg = this.viewport.querySelector('.sideview-connector-hitlayer');
    if (!this.hitSvg) {
      this.hitSvg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
      this.hitSvg.setAttribute('class', 'sideview-connector-hitlayer');
      this.hitSvg.setAttribute('width', '100%');
      this.hitSvg.setAttribute('height', '100%');
      this.viewport.insertBefore(this.hitSvg, this.viewport.firstChild);
    }

    // Toolbar
    if (!this.container.querySelector('.sideview-toolbar')) {
      var toolbar = document.createElement('div');
      toolbar.className = 'sideview-toolbar';
      toolbar.innerHTML = [
        '<button class="sideview-btn" data-action="zoom-in" title="Zoom in (+)" aria-label="Zoom in">+</button>',
        '<button class="sideview-btn" data-action="zoom-out" title="Zoom out (-)" aria-label="Zoom out">-</button>',
        '<button class="sideview-btn" data-action="zoom-reset" title="Reset view to 100% (0)" aria-label="Reset zoom">100%</button>',
        '<button class="sideview-btn" data-action="fit-all" title="Fit all cards in view (F)">Fit</button>',
        '<button class="sideview-btn" data-action="arrange-cards" title="Arrange cards in a grid">Arrange</button>',
        '<span class="sideview-toolbar-divider"></span>',
        '<button class="sideview-btn active" data-action="toggle-snap" title="Snap to Edge">Snap</button>',
        // no Auto Map here: R computes the suggestions, so only the gadget toolbar (app_ui.R) has it
        '<button class="sideview-btn" data-action="toggle-drawer" title="Show or hide the drawer (D)">Drawer</button>',
        '<button class="sideview-btn" data-action="toggle-fullscreen" title="Toggle Fullscreen Canvas" aria-label="Toggle fullscreen canvas">' + icon('fullscreen') + ' <span class="sideview-btn-label">Fullscreen</span></button>'
      ].join('');
      this.container.appendChild(toolbar);
    }

    // Palette
    if (!this.container.querySelector('.sideview-palette')) {
      var palette = document.createElement('div');
      palette.className = 'sideview-palette';
      palette.setAttribute('role', 'group');
      palette.setAttribute('aria-label', 'Highlight colour');
      var swatch = function (color, label, inner) {
        return '<button type="button" class="sideview-swatch sideview-swatch-' + color + '" data-color="' + color +
          '" title="' + label + '" aria-label="' + label + '" aria-pressed="false">' + (inner || '') + '</button>';
      };
      palette.innerHTML = [
        '<span class="sideview-palette-label">Highlight:</span>',
        swatch('blue', 'Highlight blue'),
        swatch('green', 'Highlight green'),
        swatch('amber', 'Highlight amber'),
        swatch('rose', 'Highlight rose'),
        swatch('purple', 'Highlight purple'),
        swatch('clear', 'Clear highlight', icon('close'))
      ].join('');
      this.container.appendChild(palette);
    }

    // Top bar: toolbar + palette share one wrapping flex row so they can never
    // overlap each other (older markup placed them as two floating boxes).
    var topbar = this.container.querySelector('.sideview-topbar');
    if (!topbar) {
      topbar = document.createElement('div');
      topbar.className = 'sideview-topbar';
      this.container.insertBefore(topbar, this.canvas.nextSibling);
    }
    var tb = this.container.querySelector('.sideview-toolbar');
    var pal = this.container.querySelector('.sideview-palette');
    if (tb && tb.parentNode !== topbar) topbar.appendChild(tb);
    if (pal && pal.parentNode !== topbar) topbar.appendChild(pal);

    // Overlay layer (not transformed by panzoom) for maximized cards and popovers
    this.overlay = this.container.querySelector('.sideview-overlay');
    if (!this.overlay) {
      this.overlay = document.createElement('div');
      this.overlay.className = 'sideview-overlay';
      this.container.appendChild(this.overlay);
    }

    if (this.options.mode === 'embedded') {
      this.container.classList.add('sv-embedded');
    }

    // Action Drawer
    if (!this.container.querySelector('.sideview-drawer')) {
      var drawer = document.createElement('div');
      drawer.className = 'sideview-drawer collapsed';
      drawer.innerHTML = [
        '<div class="sideview-drawer-header">',
        '  <span class="sideview-drawer-title">Tidyverse Operations</span>',
        '  <button class="sideview-icon-btn" data-action="close-drawer" title="Close drawer" aria-label="Close drawer">' + icon('close') + '</button>',
        '</div>',
        '<div class="sideview-drawer-tabs"></div>',
        '<div class="sideview-drawer-content">',
        '  <div class="sideview-tab-pane sideview-pipeline-pane" data-pane="pipeline">',
        '    <pre class="sideview-code-block"><code class="sideview-code-text">' + CODE_PLACEHOLDER + '</code></pre>',
        '  </div>',
        '  <div class="sideview-tab-pane sideview-discrepancy-pane" data-pane="discrepancy" style="display: none;">',
        '    <div class="sideview-joincheck" aria-live="polite"></div>',
        '    <div class="sideview-discrepancy-content">',
        '      <p class="sideview-drawer-desc">Connect columns between two tables to inspect discrepancies.</p>',
        '    </div>',
        '  </div>',
        '  <div class="sideview-tab-pane sideview-chat-pane" data-pane="chat" style="display: none;">',
        '    <div class="sideview-chat-messages" tabindex="0" role="log" aria-label="Copilot messages">',
        '      <div class="sideview-chat-bubble sideview-chat-assistant">',
        '        <div class="sideview-chat-bubble-text">Hello! I am your AI Copilot. Ask me questions about your tables, request transformations, or refine existing pipelines.</div>',
        '      </div>',
        '    </div>',
        '    <div class="sideview-chat-input-wrap">',
        '      <input type="text" class="sideview-chat-input" placeholder="Ask Copilot... (e.g. filter rows where age > 30)" />',
        '      <button class="sideview-btn sideview-btn-primary sideview-chat-send">Send</button>',
        '    </div>',
        '  </div>',
        '</div>',
        '<div class="sideview-drawer-actions">',
        '  <button class="sideview-btn sideview-btn-primary" data-action="inject-script" data-r-only title="Insert code into active RStudio script">Insert Script</button>',
        '  <button class="sideview-btn" data-action="send-console-exit" data-r-only title="Send code to RStudio console and exit gadget to execute immediately">Run & Exit</button>',
        '  <button class="sideview-btn" data-action="eval-env" data-r-only title="Execute code immediately in active R session environment">Run in R</button>',
        '  <button class="sideview-btn" data-action="send-console" data-r-only title="Queue code to RStudio console (executes when gadget closes)">Run Console</button>',
        '  <button class="sideview-btn" data-action="copy-code">Copy</button>',
        '  <button class="sideview-btn sideview-btn-danger" data-action="clear-operation" title="Clear current operations, connector lines, and generated code">Clear</button>',
        '  <label class="sideview-autoclear-wrap" title="Automatically clear operations after inserting into script or copying"><input type="checkbox" class="sideview-autoclear-toggle" /> Auto-clear</label>',
        '</div>'
      ].join('');
      this.container.appendChild(drawer);
    }

    // AI Natural Language Prompt Bar
    if (!this.container.querySelector('.sideview-ai-bar')) {
      var aiBar = document.createElement('div');
      aiBar.className = 'sideview-ai-bar';
      aiBar.innerHTML = [
        '<span class="sideview-ai-icon" aria-hidden="true">' + icon('sparkles') + '</span>',
        '<input type="text" class="sideview-ai-input" placeholder="Ask AI: e.g., join patients and labs on ID, impute missing values..." />',
        '<button class="sideview-ai-send" data-action="send-ai">Send</button>'
      ].join('');
      this.container.appendChild(aiBar);
    }
  };

  SideviewEngine.prototype.initPanzoom = function () {
    var self = this;
    if (typeof global.Panzoom !== 'function') {
      console.warn('Panzoom library is not loaded');
      return;
    }

    this.panzoom = global.Panzoom(this.viewport, {
      canvas: true,
      minScale: this.minScaleNow(),
      maxScale: this.options.maxScale,
      excludeClass: 'sideview-card',
      wheelRequiresModifier: this.options.mode === 'embedded'
    });

    var zoomLabel = this.container.querySelector('[data-action="zoom-reset"]');
    this.viewport.addEventListener('panzoomchange', function (e) {
      var scale = e && e.detail && typeof e.detail.scale === 'number'
        ? e.detail.scale
        : (self.panzoom ? self.panzoom.getScale() : 1);
      if (zoomLabel) zoomLabel.textContent = Math.round(scale * 100) + '%';
      self.scheduleConnectorUpdate();
    });
  };

  SideviewEngine.prototype.initEventListeners = function () {
    var self = this;

    // Palette swatch selection
    this.container.addEventListener('click', function (e) {
      var swatch = e.target.closest('.sideview-swatch');
      if (swatch) {
        var color = swatch.dataset.color;
        var swatches = self.container.querySelectorAll('.sideview-swatch');
        swatches.forEach(function (s) {
          s.classList.remove('active');
          if (s.hasAttribute('aria-pressed')) s.setAttribute('aria-pressed', 'false');
        });

        if (self.selectedColor === color) {
          self.selectedColor = null;
        } else {
          self.selectedColor = color;
          swatch.classList.add('active');
          swatch.setAttribute('aria-pressed', 'true');
        }
      }
    });

    // Toolbar button clicks
    this.container.addEventListener('click', function (e) {
      var btn = e.target.closest('[data-action]');
      if (!btn) return;
      var action = btn.dataset.action;

      var rect = self.container.getBoundingClientRect();
      var centerPoint = { clientX: rect.left + rect.width / 2, clientY: rect.top + rect.height / 2 };

      if (action === 'zoom-in' && self.panzoom) {
        self.panzoom.zoomToPoint(self.panzoom.getScale() * 1.25, centerPoint);
      } else if (action === 'zoom-out' && self.panzoom) {
        self.panzoom.zoomToPoint(self.panzoom.getScale() * 0.8, centerPoint);
      } else if (action === 'zoom-reset' && self.panzoom) {
        self.panzoom.reset();
      } else if (action === 'fit-all') {
        self.fitAll();
      } else if (action === 'arrange-cards') {
        self.arrangeCards(false);
        self.fitAll({ maxScale: 1, minScale: Math.max(READABLE_SCALE, self.minScaleNow()) });
      } else if (action === 'minimize-card') {
        var minCard = btn.closest('.sideview-card');
        if (minCard) self.toggleMinimizeCard(minCard, btn);
      } else if (action === 'maximize-card') {
        var maxCard = btn.closest('.sideview-card');
        if (maxCard) self.toggleMaximizeCard(maxCard, btn);
      } else if (action === 'toggle-snap') {
        self.options.snapToEdge = !self.options.snapToEdge;
        btn.classList.toggle('active', self.options.snapToEdge);
      } else if (action === 'toggle-drawer') {
        var drawer = self.container.querySelector('.sideview-drawer');
        if (drawer) drawer.classList.toggle('collapsed');
      } else if (action === 'supp-merge') {
        self.onSuppButton(btn);
      } else if (action === 'supp-merge-target') {
        self.closeActivePopover();
        if (btn.dataset.suppCard && btn.dataset.suppParent) {
          self.mergeSupp(btn.dataset.suppCard, btn.dataset.suppParent, btn.dataset.rdomain || null);
        }
      } else if (action === 'export-codebook') {
        self.exportCodebook();
      } else if (action === 'export-report') {
        self.exportReport();
      } else if (action === 'open-search') {
        self.toggleSearch(true);
      } else if (action === 'toggle-minimap') {
        self.toggleMinimap();
      } else if (action === 'save-workspace') {
        self.saveWorkspace();
      } else if (action === 'open-workspace') {
        self.openWorkspace();
      } else if (action === 'close-drawer') {
        var dr = self.container.querySelector('.sideview-drawer');
        if (dr) dr.classList.add('collapsed');
      } else if (action === 'toggle-fullscreen') {
        self.toggleFullscreen(btn);
      } else if (action === 'toggle-theme') {
        self.toggleTheme();
      } else if (action === 'toggle-view') {
        self.setView(self.view === 'list' ? 'canvas' : 'list');
      } else if (action === 'show-shortcuts') {
        self.toggleShortcuts(true);
      } else if (action === 'close-shortcuts') {
        self.toggleShortcuts(false);
      } else if (action === 'inject-script') {
        if (!self.sendToR('inject_script', { code: self.generatedCode }, 'Insert Script')) return;
        self.announce('Code inserted.');
        if (self.shouldAutoClear()) {
          self.clearOperations(true);
          self.showToast('Code inserted into script and operations cleared!', 'success', null, { silent: true });
        } else {
          self.showToast('Code inserted into script! (Click Clear to reset)', 'success', null, { silent: true });
        }
      } else if (action === 'send-console') {
        if (!self.sendToR('send_console', { code: self.generatedCode }, 'Run Console')) return;
        self.showToast('Queuing code to RStudio console...', 'warning');
      } else if (action === 'send-console-exit') {
        if (!self.sendToR('send_console_and_exit', { code: self.generatedCode }, 'Run & Exit')) return;
        self.showToast('Executing in RStudio console and closing gadget...', 'success');
      } else if (action === 'eval-env') {
        if (!self.sendToR('eval_env', { code: self.generatedCode, assign_to: 'sv_result' }, 'Run in R')) return;
        self.showToast('Evaluating in R environment...', 'info');
      } else if (action === 'gadget-done') {
        self.showToast('Returning code to R...', 'success');
        self.send('sideview_done', { code: isNoCode(self.generatedCode) ? '' : self.generatedCode });
      } else if (action === 'gadget-cancel') {
        self.send('sideview_cancel', { at: Date.now() });
      } else if (action === 'copy-code') {
        if (self.generatedCode) {
          copyText(self.generatedCode, btn.parentNode).then(function (copied) {
            if (!copied) {
              // Nothing is cleared: the code is still needed.
              self.showToast('Copy failed. Select the code and press Ctrl+C. Nothing was cleared.', 'error');
              return;
            }
            self.announce('Code copied.');
            btn.textContent = 'Copied!';
            setTimeout(function () { btn.textContent = 'Copy'; }, 1500);
            if (self.shouldAutoClear()) {
              self.clearOperations(true);
              self.showToast('Code copied to clipboard and operations cleared!', 'success', null, { silent: true });
            } else {
              self.showToast('Code copied to clipboard! (Click Clear to reset)', 'info', null, { silent: true });
            }
          });
        }
      } else if (action === 'show-data-model') {
        self.toggleDataModel(btn);
      } else if (action === 'copy-dm') {
        self.copyDataModel(btn);
      } else if (action === 'insert-dm') {
        var model = self.dataModel();
        if (model.pending || !model.code) return;
        // like Insert Script, but nothing is cleared: it is not the pipeline's code that was inserted
        if (self.sendToR('inject_script', { code: model.code }, 'Insert Script')) {
          self.announce('Code inserted.');
          self.showToast('Code inserted into script!', 'success', null, { silent: true });
        }
      } else if (action === 'show-pointblank') {
        self.togglePointblank(btn);
      } else if (action === 'copy-pb') {
        self.copyModelCode(btn, self.pointblankModel());
      } else if (action === 'insert-pb') {
        var pbModel = self.pointblankModel();
        if (pbModel.pending || !pbModel.code) return;
        // like Insert Script, but nothing is cleared: it is not the pipeline's code that was inserted
        if (self.sendToR('inject_script', { code: pbModel.code }, 'Insert Script')) {
          self.announce('Code inserted.');
          self.showToast('Code inserted into script!', 'success', null, { silent: true });
        }
      } else if (action === 'show-spec-check') {
        self.toggleSpecCheck(btn);
      } else if (action === 'copy-spec') {
        self.copyModelCode(btn, { pending: false, code: self.specCode || '' });
      } else if (action === 'insert-spec') {
        if (typeof self.specCode !== 'string' || !self.specCode) return;
        // like Insert Script, but nothing is cleared: it is not the pipeline's code that was inserted
        if (self.sendToR('inject_script', { code: self.specCode }, 'Insert Script')) {
          self.announce('Code inserted.');
          self.showToast('Code inserted into script!', 'success', null, { silent: true });
        }
      } else if (action === 'load-spec') {
        self.loadSpec();
      } else if (action === 'pipeline-undo') {
        self.undoPipeline();
      } else if (action === 'pipeline-redo') {
        self.redoPipeline();
      } else if (action === 'clear-operation') {
        self.clearOperations();
      } else if (action === 'toggle-suggestions') {
        if (self.suggestedConnections.length) self.hideSuggestions();
        else self.showKeys();
      } else if (action === 'suggest-mappings') {
        self.requestSuggestedMappings();
      } else if (action === 'apply-auto-clean') {
        var disc = self.lastDiscrepancy || {};
        var lastConn = self.connections.length > 0 ? self.connections[self.connections.length - 1] : null;
        self.send('apply_auto_clean', {
          discrepancy: disc,
          from_table: disc.from_table || (lastConn ? lastConn.fromTable : 'df'),
          to_table: disc.to_table || (lastConn ? lastConn.toTable : null),
          from_col: disc.from_col || (lastConn ? lastConn.fromCol : 'status'),
          to_col: disc.to_col || (lastConn ? lastConn.toCol : null)
        });
        self.showToast('Applying suggested cleanups...', 'info');
      }
    });

    // Click directly on an SVG connector spline to disconnect it
    this.container.addEventListener('click', function (e) {
      var path = e.target.closest('.sideview-connector-path, .sideview-connector-hit');
      if (!path) return;
      // Splines end on port centres; a click there is meant for the port.
      if (portFromEvent(e)) return;
      if (path.classList.contains('sideview-spline-suggested') || path.dataset.suggested) return;
      if (path._svVisible && path._svVisible.dataset.suggested) return;
      e.stopPropagation();
      var connId = path.dataset.connId;
      if (connId) {
        self.removeConnection(connId);
      }
    });

    // Right-click contextmenu on SVG spline or port to disconnect
    this.container.addEventListener('contextmenu', function (e) {
      var path = e.target.closest('.sideview-connector-path, .sideview-connector-hit');
      if (path) {
        e.preventDefault();
        e.stopPropagation();
        var connId = path.dataset.connId;
        if (connId) self.removeConnection(connId);
        return;
      }

      var port = e.target.closest('.sideview-col-port');
      if (port) {
        var colName = port.dataset.colName;
        var cardEl = port.closest('.sideview-card');
        var cardName = cardEl ? cardEl.dataset.cardName : '';
        var connsToRemove = self.connections.filter(function (c) {
          return (c.fromTable === cardName && c.fromCol === colName) ||
                 (c.toTable === cardName && c.toCol === colName);
        });
        if (connsToRemove.length > 0) {
          e.preventDefault();
          e.stopPropagation();
          connsToRemove.forEach(function (c) { self.removeConnection(c.id); });
        }
      }
    });

    // Drawer tab switching
    this.container.addEventListener('click', function (e) {
      var tab = e.target.closest('.sideview-drawer-tab');
      if (!tab) return;
      var tabName = tab.dataset.tab;
      self.activateDrawerTab(tabName);

      if (tabName === 'discrepancy') self.renderJoinCheck();
      if (tabName === 'discrepancy' && self.connections.length > 0) {
        var lastConn = self.connections[self.connections.length - 1];
        self.send('discrepancy_check', {
          table1: lastConn.fromTable,
          col1: lastConn.fromCol,
          table2: lastConn.toTable,
          col2: lastConn.toCol
        });
      }
    });

    this.initPipelineListeners();

    // Copilot Chat Submit Handling
    function submitCopilotChat() {
      var chatInput = self.container.querySelector('.sideview-chat-input');
      var chatMessages = self.container.querySelector('.sideview-chat-messages');
      if (!chatInput) return;
      var msg = chatInput.value.trim();
      if (!msg) return;

      if (chatMessages) {
        var userBubble = document.createElement('div');
        userBubble.className = 'sideview-chat-bubble sideview-chat-user';
        var userText = document.createElement('div');
        userText.className = 'sideview-chat-bubble-text';
        userText.textContent = msg;
        userBubble.appendChild(userText);
        chatMessages.appendChild(userBubble);
        chatMessages.scrollTop = chatMessages.scrollHeight;
      }

      chatInput.value = '';

      if (self.send('send_copilot_chat', {
        message: msg,
        current_code: self.generatedCode || ''
      })) {
        self.setAiBusy(true);
      }
    }

    this.container.addEventListener('click', function (e) {
      if (e.target.closest('.sideview-chat-send')) {
        submitCopilotChat();
      }

      var repBtn = e.target.closest('[data-action="chat-replace-pipeline"], .sideview-chat-replace-btn');
      if (repBtn) {
        var bubble = repBtn.closest('.sideview-chat-bubble');
        var codeBlock = bubble ? bubble.querySelector('.sideview-chat-code') : null;
        if (codeBlock && codeBlock.textContent) {
          self.updateDrawerCode(codeBlock.textContent.trim(), 'Copilot code');
          self.showToast('Pipeline replaced with the Copilot code (Ctrl+Z to undo)', 'success');
        }
      }

      var insBtn = e.target.closest('[data-action="chat-insert-editor"], .sideview-chat-insert-btn');
      if (insBtn) {
        var bubble = insBtn.closest('.sideview-chat-bubble');
        var codeBlock = bubble ? bubble.querySelector('.sideview-chat-code') : null;
        if (codeBlock && codeBlock.textContent) {
          self.send('inject_script', { code: codeBlock.textContent.trim() });
          self.announce('Code inserted.');
        }
      }
    });

    this.container.addEventListener('keydown', function (e) {
      if (e.target && e.target.classList && e.target.classList.contains('sideview-chat-input') && e.key === 'Enter') {
        e.preventDefault();
        submitCopilotChat();
      }
    });

    // AI Natural Language input submit
    var aiInput = this.container.querySelector('.sideview-ai-input');
    var aiSendBtn = this.container.querySelector('[data-action="send-ai"]');

    function submitAI() {
      if (!aiInput) return;
      var prompt = aiInput.value.trim();
      if (!prompt) return;

      var tableNames = Array.from(self.cards.values()).map(function (c) { return c.name; });
      if (self.aiBusy) return;
      var sent = self.send('run_ai_prompt', {
        prompt: prompt,
        tables: tableNames
      });
      if (sent) {
        self.setAiBusy(true);
      } else {
        self.showToast('The AI bar needs the R session (run sideview() from R).', 'warning');
        return;
      }
      aiInput.value = '';
    }

    if (aiSendBtn) {
      aiSendBtn.addEventListener('click', submitAI);
    }
    if (aiInput) {
      aiInput.addEventListener('keydown', function (e) {
        if (e.key === 'Enter') submitAI();
      });
    }

    // Cell & Column Highlighting on Table Click
    this.container.addEventListener('click', function (e) {
      if (!self.selectedColor) return;
      // Sort / filter / resize buttons live inside the th but must not highlight.
      if (e.target.closest('.sideview-th-btn, .sideview-col-resizer, [data-action]')) return;

      var th = e.target.closest('th');
      var td = e.target.closest('td');

      if (th && !e.target.closest('.sideview-col-port') && !e.target.closest('.sideview-rename-input')) {
        // Column highlight
        var colIdx = th.cellIndex;
        var table = th.closest('table');
        var cardEl = th.closest('.sideview-card');
        var cardId = cardEl ? cardEl.dataset.cardId : null;
        var colName = th.dataset.colName;

        if (table) self.highlightColumnIn(table, colIdx, colName, self.selectedColor);

        self.send('sideview_highlight_changed', {
          card_id: cardId,
          col_name: colName,
          row_idx: null,
          color: self.selectedColor
        });
      } else if (td) {
        // Individual cell highlight
        var cellCard = td.closest('.sideview-card');
        var cellTable = td.closest('table');
        var thCol = cellTable ? cellTable.querySelectorAll('th')[td.cellIndex] : null;
        var rawRowIdx = td.parentElement.dataset.rowIndex !== undefined
          ? parseInt(td.parentElement.dataset.rowIndex, 10)
          : td.parentElement.rowIndex;

        if (cellTable && cellTable._virtualTable) {
          cellTable._virtualTable.setCellHighlight(rawRowIdx, td.cellIndex, self.selectedColor);
        } else {
          var cellHighlightClass = self.selectedColor === 'clear' ? '' : 'sv-highlight-' + self.selectedColor;
          td.className = td.className.replace(/sv-highlight-\w+/g, '').replace('sideview-cell-highlight', '').trim();
          if (cellHighlightClass) {
            td.classList.add(cellHighlightClass, 'sideview-cell-highlight');
          }
        }

        self.send('sideview_highlight_changed', {
          card_id: cellCard ? cellCard.dataset.cardId : null,
          col_name: thCol ? thCol.dataset.colName : null,
          row_idx: rawRowIdx,
          color: self.selectedColor
        });
      }
    });

    // Sort Column Click
    this.container.addEventListener('click', function (e) {
      var sortBtn = e.target.closest('[data-action="sort-col"]');
      if (!sortBtn) return;
      e.stopPropagation();
      var cardEl = sortBtn.closest('.sideview-card');
      var th = sortBtn.closest('th');
      if (!cardEl || !th) return;
      var colName = sortBtn.dataset.colName || th.dataset.colName;
      self.sortColumn(cardEl, colName, th.cellIndex, sortBtn);
    });

    // Inspect Column Click -> Inspect tab
    this.container.addEventListener('click', function (e) {
      var inspectBtn = e.target.closest('[data-action="inspect-col"]');
      if (!inspectBtn) return;
      e.stopPropagation();
      var cardEl = inspectBtn.closest('.sideview-card');
      var th = inspectBtn.closest('th');
      if (!cardEl || !th) return;
      self.inspectColumn(cardEl.dataset.cardName, inspectBtn.dataset.colName || th.dataset.colName);
    });

    // Card header: the row-filter menu
    this.container.addEventListener('click', function (e) {
      var rowBtn = e.target.closest('[data-action="row-filters"]');
      if (!rowBtn) return;
      e.stopPropagation();
      var cardEl = rowBtn.closest('.sideview-card');
      if (cardEl) self.openRowFilterMenu(cardEl, rowBtn);
    });

    // Missing-value badge of a column header: show those rows
    this.container.addEventListener('click', function (e) {
      var badge = e.target.closest('[data-action="na-filter"]');
      if (!badge) return;
      e.stopPropagation();
      var cardEl = badge.closest('.sideview-card');
      var th = badge.closest('th');
      if (cardEl && th) self.openNaMenu(cardEl.dataset.cardName, th.dataset.colName, badge);
    });

    // Filter Column Click
    this.container.addEventListener('click', function (e) {
      var filterBtn = e.target.closest('[data-action="filter-col"]');
      if (!filterBtn) return;
      e.stopPropagation();
      var cardEl = filterBtn.closest('.sideview-card');
      var th = filterBtn.closest('th');
      if (!cardEl || !th) return;
      var colName = filterBtn.dataset.colName || th.dataset.colName;
      self.openFilterPopover(cardEl, colName, th.cellIndex, filterBtn);
    });

    // Column Connection Port Handling (Click port, click header, drag-to-connect, live draft spline)
    var draftPath = null;

    function cleanupDraft() {
      if (draftPath && draftPath.parentNode) {
        draftPath.parentNode.removeChild(draftPath);
      }
      draftPath = null;
      if (self.activePort && self.activePort.element) {
        self.activePort.element.classList.remove('connecting');
      }
      self.activePort = null;
      document.removeEventListener('mousemove', onDraftMove);
    }
    self.cleanupDraft = cleanupDraft;

    function onDraftMove(moveEvent) {
      if (!self.activePort || !draftPath) return;
      var viewportRect = self.viewport.getBoundingClientRect();
      var scale = self.panzoom ? self.panzoom.getScale() : 1;
      var r1 = self.activePort.element.getBoundingClientRect();
      var p1 = {
        x: (r1.left + r1.width / 2 - viewportRect.left) / scale,
        y: (r1.top + r1.height / 2 - viewportRect.top) / scale
      };
      var p2 = {
        x: (moveEvent.clientX - viewportRect.left) / scale,
        y: (moveEvent.clientY - viewportRect.top) / scale
      };
      draftPath.setAttribute('d', self.getBezierPath(p1, p2));
    }

    function startConnection(port, cardEl) {
      cleanupDraft();
      // a keyboard connect in progress gives way to the mouse
      if (self.access) self.access.cancelConnect(true);
      var cardId = cardEl.dataset.cardId;
      var cardName = cardEl.dataset.cardName;
      var colName = port.dataset.colName;

      self.activePort = { cardId: cardId, cardName: cardName, colName: colName, element: port };
      port.classList.add('connecting');

      draftPath = document.createElementNS('http://www.w3.org/2000/svg', 'path');
      draftPath.setAttribute('class', 'sideview-connector-path sideview-connector-draft');
      self.svg.appendChild(draftPath);
      document.addEventListener('mousemove', onDraftMove);
      self.showToast('Connecting ' + cardName + '.' + colName + ' — click another column or port to link', 'info');
    }

    function completeConnection(targetPort, targetCardEl) {
      if (!self.activePort) return;
      var toCardId = targetCardEl.dataset.cardId;
      var toCardName = targetCardEl.dataset.cardName;
      var toColName = targetPort.dataset.colName;

      // Guard: Ignore if clicking the same active starting port
      if (targetPort === self.activePort.element) {
        return;
      }

      if (self.activePort.cardId === toCardId) {
        self.showToast('Cannot link columns within the same table', 'warning');
        cleanupDraft();
        return;
      }

      var fromCard = self.activePort.cardId;
      var fromTable = self.activePort.cardName;
      var fromCol = self.activePort.colName;
      var fromElement = self.activePort.element;

      cleanupDraft();

      self.addConnection({
        fromCard: fromCard,
        fromTable: fromTable,
        fromCol: fromCol,
        fromElement: fromElement,
        toCard: toCardId,
        toTable: toCardName,
        toCol: toColName,
        toElement: targetPort,
        type: self.CLICK_JOIN_TYPE
      });

      self.showToast('Linked ' + fromTable + '.' + fromCol + ' ↔ ' + toCardName + '.' + toColName, 'success');
    }

    this.container.addEventListener('click', function (e) {
      var port = portFromEvent(e);
      var th = port ? port.closest('th') : e.target.closest('th');

      // A real mouse press already ran through the mousedown handler below;
      // handling the trailing click again would start a phantom draft.
      if (port && self._portDownHandled === port) {
        self._portDownHandled = null;
        return;
      }
      self._portDownHandled = null;

      // Header tool buttons (sort / filter / resize / missing badge) never connect.
      if (e.target.closest('.sideview-th-btn, .sideview-na-badge, .sideview-col-resizer, .sideview-rename-input')) return;

      if (!self.activePort) {
        if (port) {
          e.stopPropagation();
          var cardEl = port.closest('.sideview-card');
          if (cardEl) startConnection(port, cardEl);
        }
      } else {
        // Active port is set (connecting)
        if (port) {
          e.stopPropagation();
          if (port === self.activePort.element) return;
          var cardEl = port.closest('.sideview-card');
          if (cardEl) completeConnection(port, cardEl);
          return;
        }

        if (th) {
          var targetPort = th.querySelector('.sideview-col-port');
          var cardEl = th.closest('.sideview-card');
          if (targetPort && cardEl) {
            if (targetPort === self.activePort.element) return;
            e.stopPropagation();
            completeConnection(targetPort, cardEl);
            return;
          }
        }

        // Click outside or canvas background cancels draft
        if (!e.target.closest('.sideview-drawer') && !e.target.closest('.sideview-toolbar')) {
          cleanupDraft();
        }
      }
    });

    // Drag-to-connect support
    this.container.addEventListener('mousedown', function (e) {
      if (typeof e.button === 'number' && e.button !== 0) return;
      var port = portFromEvent(e);
      if (!port) return;
      var cardEl = port.closest('.sideview-card');
      if (!cardEl) return;
      e.stopPropagation();
      self._portDownHandled = port;

      // If already connecting, do not re-initialize on starting port
      if (self.activePort) {
        if (port !== self.activePort.element) {
          completeConnection(port, cardEl);
        }
        return;
      }

      var startX = e.clientX;
      var startY = e.clientY;
      var dragged = false;

      startConnection(port, cardEl);

      function onPointerDragMove(moveEvt) {
        if (Math.abs(moveEvt.clientX - startX) > 4 || Math.abs(moveEvt.clientY - startY) > 4) {
          dragged = true;
        }
      }

      function onPointerDragUp(upEvt) {
        document.removeEventListener('mousemove', onPointerDragMove);
        document.removeEventListener('mouseup', onPointerDragUp);

        if (dragged) {
          var targetPort = portAtPoint(upEvt.clientX, upEvt.clientY, true);
          var targetCard = targetPort ? targetPort.closest('.sideview-card') : null;
          if (targetPort && targetPort !== port && targetCard) {
            completeConnection(targetPort, targetCard);
            return;
          }
          cleanupDraft();
        }
      }

      document.addEventListener('mousemove', onPointerDragMove);
      document.addEventListener('mouseup', onPointerDragUp);
    });

    // Column Width Resizing via drag on .sideview-col-resizer
    this.container.addEventListener('mousedown', function (e) {
      var resizer = e.target.closest('.sideview-col-resizer');
      if (!resizer) return;
      e.stopPropagation();
      e.preventDefault();

      var th = resizer.closest('th');
      if (!th) return;

      var startX = e.clientX;
      var startWidth = th.offsetWidth;
      resizer.classList.add('is-resizing');

      function onColResizeMove(moveEvt) {
        var dx = moveEvt.clientX - startX;
        var newWidth = Math.max(65, startWidth + dx);
        th.style.width = newWidth + 'px';
        th.style.minWidth = newWidth + 'px';
        self.scheduleConnectorUpdate();
      }

      function onColResizeUp() {
        resizer.classList.remove('is-resizing');
        document.removeEventListener('mousemove', onColResizeMove);
        document.removeEventListener('mouseup', onColResizeUp);
        self.updateConnectors();
      }

      document.addEventListener('mousemove', onColResizeMove);
      document.addEventListener('mouseup', onColResizeUp);
    });

    // A card sized by hand (the CSS resize corner) is marked data-sv-user-sized, so the
    // Accessible canvas keeps its size while auto-sized cards grow with the larger text.
    this.container.addEventListener('pointerdown', function (e) {
      if (e.button !== 0) return;
      var card = e.target && e.target.closest ? e.target.closest('.sideview-card') : null;
      if (!card || !self.container.contains(card) || card.classList.contains('is-maximized') ||
          card.classList.contains('is-minimized') || card.getAttribute('data-sv-user-sized') === 'true') return;
      self.beginCardResize(card, e);
    });
    this.listenGlobal(document, 'pointerup', function () { self.endCardResize(); });
    this.listenGlobal(document, 'pointercancel', function () { self.endCardResize(); });

    // Pressing Escape cancels a draft connection, closes the filter popover,
    // or restores a maximized card (in that order).
    this.listenGlobal(document, 'keydown', function (e) {
      if (e.key !== 'Escape') return;
      if (self.container.querySelector('.sideview-search-scrim')) {
        if (self.ownsKeyboard()) self.toggleSearch(false);
        return;
      }
      if (self.toggleShortcuts && self.container.querySelector('.sideview-shortcuts-scrim')) {
        if (self.ownsKeyboard()) self.toggleShortcuts(false);
        return;
      }
      if (self.activePort) {
        cleanupDraft();
        self.showToast('Cancelled column connection', 'info');
        return;
      }
      if (self.closeActivePopover && self.closeActivePopover()) return;
      // an open date-rule row closes and keeps the code as it was
      if (self.ruleDraft && self.ownsKeyboard() && self.closeRuleRow()) return;
      var maxed = self.overlay ? self.overlay.querySelector('.sideview-card.is-maximized') : null;
      if (maxed) {
        self.toggleMaximizeCard(maxed, maxed.querySelector('[data-action="maximize-card"]'));
        return;
      }
      // last in line: nothing else took Escape (a field being typed in keeps it)
      if (self.suggestedConnections.length && self.ownsKeyboard() && !isTypingTarget(e.target)) {
        self.hideSuggestions();
      }
    });

    // Single-key canvas shortcuts (listed by "?"). They never fire while the
    // user types in a field, and an embedded widget only reacts once it has
    // focus, so keys typed elsewhere on a Quarto/R Markdown page are left alone.
    this.container.addEventListener('pointerdown', function (e) {
      if (!self.container.contains(document.activeElement) && !isTypingTarget(e.target)) {
        try { self.container.focus({ preventScroll: true }); } catch (err) { self.container.focus(); }
      }
    });
    // Ctrl+K / Cmd+K opens the card search, also from inside a text field.
    this.listenGlobal(document, 'keydown', function (e) {
      if (!(e.ctrlKey || e.metaKey) || e.altKey || e.shiftKey || e.defaultPrevented) return;
      if (String(e.key).toLowerCase() !== 'k' || !self.ownsKeyboard()) return;
      e.preventDefault();
      self.toggleSearch(true);
    });
    this.listenGlobal(document, 'keydown', function (e) {
      if (e.ctrlKey || e.metaKey || e.altKey || e.defaultPrevented) return;
      if (isTypingTarget(e.target) || !self.ownsKeyboard()) return;
      if (!self.shortcutsOn()) return;
      var k = e.key;
      var open = !!self.container.querySelector('.sideview-shortcuts-scrim');
      var rect = self.container.getBoundingClientRect();
      var centre = { clientX: rect.left + rect.width / 2, clientY: rect.top + rect.height / 2 };
      var handled = true;
      if (k === '?') self.toggleShortcuts();
      else if (open) handled = false;
      else if (k === 'f' || k === 'F') self.fitAll();
      else if (k === '0' && self.panzoom) self.panzoom.reset();
      else if ((k === '+' || k === '=') && self.panzoom) self.panzoom.zoomToPoint(self.panzoom.getScale() * 1.25, centre);
      else if ((k === '-' || k === '_') && self.panzoom) self.panzoom.zoomToPoint(self.panzoom.getScale() * 0.8, centre);
      else if (k === 't' || k === 'T') self.toggleTheme();
      else if (k === 'm' || k === 'M') self.toggleMinimap();
      else if (k === 'l' || k === 'L') self.toggleLabelsRow();
      else if (k === 'd' || k === 'D') {
        var drawerEl = self.container.querySelector('.sideview-drawer');
        if (drawerEl) drawerEl.classList.toggle('collapsed');
      } else if (k === '/') {
        var ai = self.container.querySelector('.sideview-ai-input');
        if (ai) ai.focus(); else handled = false;
      } else handled = false;
      if (handled) e.preventDefault();
    });

    // Inline Column Renaming via Double Click on column name
    this.container.addEventListener('dblclick', function (e) {
      var head = e.target.closest('.sideview-card-header');
      if (head && !e.target.closest('button, input, select, textarea, [data-action]')) {
        var headCard = head.closest('.sideview-card');
        if (headCard) {
          e.preventDefault();
          self.zoomToCard(headCard);
        }
        return;
      }
      var colNameEl = e.target.closest('.sideview-col-name');
      if (!colNameEl) return;

      var currentName = colNameEl.textContent.trim();
      var cardEl = colNameEl.closest('.sideview-card');
      var cardName = cardEl ? cardEl.dataset.cardName : '';
      var th = colNameEl.closest('th');

      var input = document.createElement('input');
      input.type = 'text';
      input.className = 'sideview-rename-input';
      input.value = currentName;

      colNameEl.style.display = 'none';
      colNameEl.parentNode.insertBefore(input, colNameEl);
      input.focus();
      input.select();

      function finishRename() {
        input.removeEventListener('blur', finishRename);
        var newName = input.value.trim();
        input.remove();
        colNameEl.style.display = '';

        if (newName && newName !== currentName) {
          colNameEl.textContent = newName;
          var table = (th && th.closest('table')) || {};
          if (table._virtualTable) {
            table._virtualTable.renameColumn(currentName, newName, th.cellIndex);
          }
          if (th) {
            th.dataset.colName = newName;
            var port = th.querySelector('.sideview-col-port');
            if (port) port.dataset.colName = newName;
            th.querySelectorAll('.sideview-th-btn').forEach(function (b) {
              b.dataset.colName = newName;
              var label = b.getAttribute('aria-label');
              if (label) b.setAttribute('aria-label', label.split(' ')[0] + ' ' + newName);
            });
            var badge = th.querySelector('.sideview-na-badge');
            if (badge) {
              badge.setAttribute('aria-label', naLabel(parseInt(badge.getAttribute('aria-label'), 10), newName,
                badge.getAttribute('data-na-first')));
            }
          }
          self.forgetColumnProfiles(cardName);
          var inspected = self.inspectTarget;
          if (inspected && inspected.table === cardName && inspected.column === currentName) inspected.column = newName;
          self.pipeline.add({ kind: 'rename', table: cardName, from: currentName, to: newName }, 'rename');
          self.listHook('renderTable', cardName);
          self.send('column_renamed', {
            table: cardName,
            old_col: currentName,
            new_col: newName
          });
        }
      }

      input.addEventListener('blur', finishRename);
      input.addEventListener('keydown', function (evt) {
        if (evt.key === 'Enter') {
          input.removeEventListener('blur', finishRename);
          finishRename();
        } else if (evt.key === 'Escape') {
          input.removeEventListener('blur', finishRename);
          input.remove();
          colNameEl.style.display = '';
        }
      });
    });

    // Window resize & Fullscreen change connector synchronization
    if (typeof window !== 'undefined' && typeof window.addEventListener === 'function') {
      this.listenGlobal(window, 'resize', function () {
        self.scheduleConnectorUpdate();
      });
    }
    var onFullscreenChange = function () {
      var fsBtn = self.container.querySelector('[data-action="toggle-fullscreen"]');
      var isFs = self.isNativeFullscreen() || self.container.classList.contains('sv-pseudo-fullscreen');
      if (fsBtn) fsBtn.classList.toggle('active', isFs);
      self.scheduleConnectorUpdate();
    };
    if (typeof document !== 'undefined' && typeof document.addEventListener === 'function') {
      this.listenGlobal(document, 'fullscreenchange', onFullscreenChange);
      this.listenGlobal(document, 'webkitfullscreenchange', onFullscreenChange);
    }
  };

  // `first`: the rows a card holds when it holds fewer than the badge counts and R cannot page the rest
  function naFirstNote(first) {
    return first != null ? ', filter covers the first ' + first + ' rows only' : '';
  }

  function naLabel(n, colName, first) {
    return n + ' missing values in ' + colName + '. ' +
      (first != null ? 'Filter the first ' + first + ' rows shown' : 'Show these rows');
  }

  // A column's missing-value badge, a button: the twin of render_col_profiling() in R/app_ui.R.
  // `counts` is {na, blank} of `total` rows; `preview` says those are preview rows only.
  function naBadgeHtml(colName, counts, preview, first) {
    var n = counts ? Number(counts.na) : 0;
    if (!(n > 0)) return '';
    var pct = Number(counts.pct); // R's figure, so every card reads the same
    var title = n + ' missing values (' + (pct === 0 ? '<0.1%' : pct.toFixed(1) + '%') + ')' +
      (counts.blank > 0 ? ' + ' + counts.blank + ' blank' : '') + (preview ? ', preview rows only' : '') + naFirstNote(first);
    return '<div class="col-header-profile">' +
      '<button type="button" class="sideview-na-badge' + (pct > 50 ? ' is-high' : '') + '" data-action="na-filter"' +
      ' title="' + escapeHtml(title) + '"' +
      (first != null ? ' data-na-first="' + first + '"' : '') +
      ' aria-label="' + escapeHtml(naLabel(n, colName, first)) + '"' +
      ' aria-haspopup="menu" aria-expanded="false">' +
      '<span class="sideview-na-pill">' + escapeHtml(pct === 0 ? '<0.1% NA' : pct + '% NA') + '</span></button></div>';
  }

  /**
   * Add a table card to the canvas
   */
  SideviewEngine.prototype.addCard = function (cardData, index) {
    var self = this;
    var cardId = cardData.id || 'card_' + (index !== undefined ? index : Date.now());
    var cardName = cardData.name || 'Table_' + (index + 1);

    var cardEl = document.createElement('div');
    cardEl.className = 'sideview-card panzoom-exclude';
    cardEl.dataset.cardId = cardId;
    cardEl.dataset.cardName = cardName;
    if (cardData.derived) cardEl.dataset.derived = 'true';

    // Positioning
    var hasPos = cardData.x != null || cardData.y != null;
    var initialX = cardData.x != null ? cardData.x : 40 + (index * 360);
    var initialY = cardData.y != null ? cardData.y : 60 + ((index % 2) * 50);
    cardEl.style.left = initialX + 'px';
    cardEl.style.top = initialY + 'px';
    // No saved position: flowed into a grid by arrangeCards() on first layout.
    if (!hasPos) cardEl.dataset.autoPlace = 'true';

    // Build Card Header
    var header = document.createElement('div');
    header.className = 'sideview-card-header';
    var dimsText = cardData.dims ? fmtCount(cardData.dims[0]) + ' × ' + fmtCount(cardData.dims[1]) : '';
    // A lazy widget card holds a preview of a larger table: say so (the widget never has the rest).
    var shownRows = previewRowCount(cardData.data);
    var tableRowCount = cardData.totalRows != null ? Number(cardData.totalRows) : NaN;
    var isLazyCard = !!cardData.lazy;
    // A module card with `remote` is served whole by R (row windows, sorts, checks), however few rows it carries.
    var isTruncated = !!cardData.truncated;
    var isPreviewCard = (isLazyCard || isTruncated) && !cardData.remote;
    if (isPreviewCard && shownRows != null && tableRowCount > shownRows) {
      dimsText = previewBadgeText(shownRows, tableRowCount);
    }
    if (!isNaN(tableRowCount)) cardEl.dataset.tableRows = String(tableRowCount);
    if (isLazyCard) cardEl.dataset.lazy = String(cardData.lazy);
    if (isTruncated) cardEl.dataset.truncated = 'true';
    if (cardData.codeRef) cardEl.dataset.codeRef = String(cardData.codeRef);
    // a card from a dm: as the gadget's data-dm, data-dm-keys and data-source (JSON text)
    if (cardData.dm) cardEl.dataset.dm = JSON.stringify(cardData.dm);
    if (cardData.dmKeys) cardEl.dataset.dmKeys = JSON.stringify(cardData.dmKeys);
    if (cardData.dataSource) cardEl.dataset.source = JSON.stringify(cardData.dataSource);
    // the columns the table is grouped by (sent only when there are any)
    if (cardData.group_cols) cardEl.dataset.groupCols = JSON.stringify(cardData.group_cols);
    cardEl.dataset.rowsBasis = isPreviewCard ? 'preview' : 'full';
    if ((isLazyCard || isTruncated) && shownRows != null) cardEl.dataset.previewRows = String(shownRows);
    header.innerHTML = [
      '<div class="sideview-card-title-group">',
      '  <span class="sideview-card-title">' + escapeHtml(cardName) + '</span>',
      '  <span class="sideview-badge sideview-badge-type">' + escapeHtml(cardData.type || 'grid') + '</span>',
      dimsText ? '  <span class="sideview-badge sideview-badge-dims">' + escapeHtml(dimsText) + '</span>' : '',
      '</div>',
      '<div class="sideview-card-actions">',
      cardData.type === 'grid' && cardData.data
        ? '  <button type="button" class="sideview-icon-btn sideview-row-filter-btn" data-action="row-filters" title="Row filters for ' +
          escapeHtml(cardName) + '" aria-label="Row filters for ' + escapeHtml(cardName) +
          '" aria-haspopup="menu" aria-expanded="false" data-sv-icon="filter">' + icon('filter') + '</button>'
        : '',
      '  <button class="sideview-icon-btn" data-action="maximize-card" title="Maximize card" aria-label="Maximize card" data-sv-icon="maximize">' + icon('maximize') + '</button>',
      '  <button class="sideview-icon-btn" data-action="sync-scroll" title="Synchronize vertical &amp; horizontal scrolling" aria-label="Synchronize scrolling" data-sv-icon="link">' + icon('link') + '</button>',
      '  <button class="sideview-icon-btn" data-action="minimize-card" title="Collapse card" aria-label="Collapse card" data-sv-icon="minus">' + icon('minus') + '</button>',
      '</div>'
    ].join('');
    cardEl.appendChild(header);

    // Build Card Body
    var body = document.createElement('div');
    body.className = 'sideview-card-body';

    if (cardData.type === 'grid' && cardData.data) {
      var table = document.createElement('table');
      table.className = 'sideview-table sideview-table-virtual';
      ensureTableCaption(table, cardName);

      // Header row
      var thead = document.createElement('thead');
      var headerRow = document.createElement('tr');
      var colNames = Object.keys(cardData.data);
      var colTypes = cardData.col_types || {};
      // the badges' counts are of the whole table unless R could count only its preview
      var naCounts = cardData.naCounts || {};
      var naPreview = cardData.naBasis === 'preview';
      var naFirst = !naPreview && isPreviewCard && shownRows != null && Number(cardData.naRows) > shownRows
        ? shownRows : null;

      colNames.forEach(function (colName) {
        var th = document.createElement('th');
        th.dataset.colName = colName;
        var colType = colTypes[colName] || '';
        if (colType) th.dataset.colType = colType;
        var colLabel = cardData.col_labels && cardData.col_labels[colName];
        th.title = colLabel ? String(colLabel) : (colType ? colName + ' (' + colType + ')' : colName);
        var safeName = escapeHtml(colName);
        th.innerHTML = [
          '<div class="col-header-wrap">',
          '  <div class="col-header-left">',
          '    <span class="sideview-col-name">' + safeName + '</span>',
          colType ? '    <span class="sideview-col-type">(' + escapeHtml(colType) + ')</span>' : '',
          '  </div>',
          '  <div class="col-header-tools">',
          '    <button class="sideview-th-btn sideview-sort-btn" data-action="sort-col" data-col-name="' + safeName + '" title="Sort column (Asc / Desc / Reset)" aria-label="Sort ' + safeName + '" data-sv-icon="sort">' + icon('sort') + '</button>',
          '    <button class="sideview-th-btn sideview-filter-btn" data-action="filter-col" data-col-name="' + safeName + '" title="Filter column" aria-label="Filter ' + safeName + '" data-sv-icon="filter">' + icon('filter') + '</button>',
          '    <button class="sideview-th-btn sideview-inspect-btn" data-action="inspect-col" data-col-name="' + safeName + '" title="Inspect column" aria-label="Inspect ' + safeName + '" data-sv-icon="inspect">' + icon('inspect') + '</button>',
          '    <span class="sideview-col-port" data-col-name="' + safeName + '" title="Connect to map field"></span>',
          '  </div>',
          Object.prototype.hasOwnProperty.call(naCounts, colName)
            ? naBadgeHtml(colName, naCounts[colName], naPreview, naFirst) : '',
          '</div>',
          '<span class="sideview-col-resizer" title="Drag to resize column width"></span>'
        ].join('');
        headerRow.appendChild(th);
      });
      thead.appendChild(headerRow);
      table.appendChild(thead);

      body.appendChild(table);

      // Initialize VirtualTable for high-performance DOM viewport
      // NaN and Inf arrive as strings in the columns `encoded` names; decode them here, once, into
      // a copy, so the card data itself stays as it was sent
      var values = cardData.data;
      var encoded = asArray(cardData.encoded);
      if (encoded.length) {
        values = Object.assign({}, values);
        encoded.forEach(function (col) {
          if (values[col]) values[col] = global.SideviewPipeline.decodeDoubles(asArray(values[col]));
        });
      }

      var vTable = new VirtualTable(table, {
        rowHeight: self.rowHeightNow(),
        buffer: 10,
        data: values,
        colNames: colNames,
        colTypes: colTypes,
        declaredNa: cardData.declared_na,
        numericCols: asArray(cardData.numeric_cols)
      });
      cardEl._virtualTable = table._virtualTable = vTable;
    } else if (cardData.html_content) {
      body.innerHTML = cardData.html_content;
    }

    cardEl.appendChild(body);
    this.viewport.appendChild(cardEl);

    // Register card in memory
    var cardMeta = {
      id: cardId,
      name: cardName,
      element: cardEl,
      body: body,
      x: initialX,
      y: initialY,
      colLabels: cardData.col_labels || null,
      colInexact: cardData.col_inexact === undefined ? null : cardData.col_inexact,
      cdisc: cardData.cdisc || null,
      derivedInputs: cardData.derived ? asArray(cardData.derived.inputs).map(String) : null,
      colNames: importedColNames(cardEl, cardEl._virtualTable)
    };
    this.cards.set(cardId, cardMeta);
    this.renderCdiscBadge(cardMeta);
    this.renderSpecBadge(cardMeta);
    this.syncLabelsRow(cardMeta);

    // Setup Drag and Drop
    this.setupCardDrag(cardEl, cardMeta);

    // Setup Synchronized Scroll
    this.setupScrollSync(cardMeta);
    this.syncTableMeta();

    // R pages the rest of a remote card: the preview is what the card holds.
    if (cardData.remote && cardEl._virtualTable) {
      if (!isNaN(tableRowCount)) cardEl.dataset.totalRows = String(tableRowCount);
      cardMeta.virtualTable = cardEl._virtualTable;
      this.attachRemoteRows(cardEl, cardId, cardName, cardEl._virtualTable);
    }
    this.observeCardSize(cardEl);
    this.scheduleSnapshot();
  };

  /**
   * Tell the pipeline which cards are lazy (arrow / duckdb) and how R names them, from the
   * card's data-lazy / data-code-ref: the gadget's server-rendered attributes or the widget's JSON.
   */
  SideviewEngine.prototype.syncTableMeta = function () {
    var self = this;
    var meta = {};
    this.cards.forEach(function (c) {
      var d = (c.element && c.element.dataset) || {};
      var vt = c.virtualTable || (c.element && c.element._virtualTable);
      // the number columns, by the names R knows them: a table filter on duckdb tests them for NaN too
      var numericCols = !vt || !vt.sourceColNames ? [] : vt.sourceColNames.filter(function (source, i) {
        return global.SideviewPipeline.missingKind(vt.filterType(vt.colNames[i])) === 'number';
      });
      meta[c.name] = {
        numericCols: numericCols,
        lazy: d.lazy || null, codeRef: d.codeRef || null,
        // R class names; setTables maps them to kinds (Date, date-time, numeric, ...) for the date-rule check
        kinds: (vt && vt.colTypes) || {},
        // the card's column order, and whether its rows are only a preview: a lazy card in a widget, or one R
        // can only answer from its preview (no duckdb, or a lost link: markCardPreview() syncs again)
        columns: self.cardColNames(c.name),
        partial: d.rowsBasis === 'preview',
        // for the dm: where the card came from, and what the export may take from it. Only a data
        // frame (or lazy table) card has the engine's grid; gt, flextable and htmlwidget cards do not.
        dm: parseJsonText(d.dm),
        dmKeys: parseJsonText(d.dmKeys),
        source: parseJsonText(d.source),
        derived: d.derived === 'true',
        tabular: !!vt,
        colNames: c.colNames || [],
        groupCols: parseJsonText(d.groupCols)
      };
    });
    this.pipeline.setTables(meta);
    this.updateSuggestButton();
    // a card came or went: the Merge into buttons name their targets on the canvas
    this.refreshSuppButtons();
    this.stackCardsChanged();
    this.compareCardsChanged();
    if (this.listView) this.listView.syncTables();
    this.reconcileDerived();
  };

  /** 'arrow' | 'duckdb' when the table is lazy, else null. */
  SideviewEngine.prototype.tableLazyKind = function (table) {
    return this.pipeline.lazyKind(table);
  };

  /**
   * Drag and drop table cards with snap-to-edge docking logic
   */
  SideviewEngine.prototype.setupCardDrag = function (cardEl, cardMeta) {
    var self = this;
    var header = cardEl.querySelector('.sideview-card-header');
    if (!header) return;

    var isDragging = false;
    var startPointerX = 0;
    var startPointerY = 0;
    var startCardX = 0;
    var startCardY = 0;

    function startDrag(e) {
      if (isDragging) return;
      if (typeof e.button === 'number' && e.button !== 0) return;
      if (e.target.closest('button') || e.target.closest('input')) return;
      if (cardEl.classList.contains('is-maximized')) return;
      // Browsers fire pointerdown then mousedown for one press; listen to a
      // single event family so each move is handled exactly once.
      var usePointer = e.type === 'pointerdown';
      var moveType = usePointer ? 'pointermove' : 'mousemove';
      var upType = usePointer ? 'pointerup' : 'mouseup';

      isDragging = true;
      cardEl.classList.add('is-dragging');
      if (header.setPointerCapture && e.pointerId !== undefined) {
        try { header.setPointerCapture(e.pointerId); } catch (err) {}
      }

      var scale = self.panzoom ? self.panzoom.getScale() : 1;
      startPointerX = e.clientX;
      startPointerY = e.clientY;
      startCardX = parseFloat(cardEl.style.left) || 0;
      startCardY = parseFloat(cardEl.style.top) || 0;

      function onPointerMove(moveEvent) {
        if (!isDragging) return;

        var scaleCurrent = self.panzoom ? self.panzoom.getScale() : 1;
        var dx = (moveEvent.clientX - startPointerX) / scaleCurrent;
        var dy = (moveEvent.clientY - startPointerY) / scaleCurrent;

        var targetX = startCardX + dx;
        var targetY = startCardY + dy;

        // Snap-to-edge calculation
        if (self.options.snapToEdge) {
          var snapThreshold = self.options.snapThreshold || 20;
          var cardWidth = cardEl.offsetWidth;
          var cardHeight = cardEl.offsetHeight;

          self.cards.forEach(function (other, otherId) {
            if (otherId === cardMeta.id) return;

            var otherEl = other.element;
            var ox = parseFloat(otherEl.style.left) || 0;
            var oy = parseFloat(otherEl.style.top) || 0;
            var ow = otherEl.offsetWidth;
            var oh = otherEl.offsetHeight;

            // Snap left-to-left
            if (Math.abs(targetX - ox) < snapThreshold) {
              targetX = ox;
            }
            // Snap left-to-right edge
            else if (Math.abs(targetX - (ox + ow + 16)) < snapThreshold) {
              targetX = ox + ow + 16;
            }
            // Snap right-to-left edge
            else if (Math.abs((targetX + cardWidth + 16) - ox) < snapThreshold) {
              targetX = ox - cardWidth - 16;
            }

            // Snap top-to-top
            if (Math.abs(targetY - oy) < snapThreshold) {
              targetY = oy;
            }
            // Snap top-to-bottom edge
            else if (Math.abs(targetY - (oy + oh + 16)) < snapThreshold) {
              targetY = oy + oh + 16;
            }
          });
        }

        cardEl.style.left = targetX + 'px';
        cardEl.style.top = targetY + 'px';
        cardMeta.x = targetX;
        cardMeta.y = targetY;

        // Update SVG bezier connectors during drag (batched per frame)
        self.scheduleConnectorUpdate();
      }

      function onPointerUp(upEvent) {
        if (!isDragging) return;
        isDragging = false;
        cardEl.classList.remove('is-dragging');
        if (header.releasePointerCapture && upEvent.pointerId !== undefined) {
          try { header.releasePointerCapture(upEvent.pointerId); } catch (err) {}
        }

        document.removeEventListener(moveType, onPointerMove);
        document.removeEventListener(upType, onPointerUp);
        self.updateConnectors();

        self.send('sideview_card_moved', {
          card_id: cardMeta.id,
          x: cardMeta.x,
          y: cardMeta.y
        });
        self.scheduleSnapshot();
      }

      document.addEventListener(moveType, onPointerMove);
      document.addEventListener(upType, onPointerUp);
    }

    header.addEventListener('pointerdown', startDrag);
    header.addEventListener('mousedown', startDrag);
  };

  /**
   * Scan and initialize pre-rendered DOM cards (e.g. from Shiny Gadget mode)
   */
  SideviewEngine.prototype.initExistingCards = function () {
    var self = this;
    if (!this.viewport) return;
    var existingCards = this.viewport.querySelectorAll('.sideview-card');
    existingCards.forEach(function (cardEl, index) {
      var cardId = cardEl.dataset.cardId || cardEl.id || ('card_' + index);
      var cardName = cardEl.dataset.cardName || ('Table_' + (index + 1));
      var body = cardEl.querySelector('.sideview-card-body');
      var table = cardEl.querySelector('.sideview-table');
      var vTable = null;
      if (table) ensureTableCaption(table, cardName);
      if (table && !table._virtualTable) {
        vTable = new VirtualTable(table, {
          rowHeight: self.rowHeightNow(),
          buffer: 10
        });
        cardEl._virtualTable = table._virtualTable = vTable;
        self.attachRemoteRows(cardEl, cardId, cardName, vTable);
      }
      var cardMeta = {
        id: cardId,
        name: cardName,
        element: cardEl,
        body: body,
        virtualTable: vTable,
        x: parseFloat(cardEl.style.left) || 0,
        y: parseFloat(cardEl.style.top) || 0,
        colLabels: parseJsonAttr(cardEl, 'data-col-labels'),
        cdisc: parseJsonAttr(cardEl, 'data-cdisc'),
        colNames: importedColNames(cardEl, cardEl._virtualTable)
      };
      self.cards.set(cardId, cardMeta);
      self.renderCdiscBadge(cardMeta);
      self.renderSpecBadge(cardMeta);
      self.syncLabelsRow(cardMeta);
      self.setupCardDrag(cardEl, cardMeta);
      self.setupScrollSync(cardMeta);
    });
    this.syncTableMeta();
  };

  /**
   * The server lost the link to a lazy card's table and answers from its preview rows from
   * now on: label the card that way and let its row windows follow the preview.
   */
  SideviewEngine.prototype.markCardPreview = function (cardId) {
    var meta = this.cards.get(cardId);
    var el = meta && meta.element;
    if (!el || rowsBasis(el) === 'preview') return;
    el.dataset.rowsBasis = 'preview';
    var vt = el._virtualTable;
    var shown = vt ? vt.totalRows : null;
    var total = tableRows(el);
    var badge = el.querySelector('.sideview-badge-dims');
    if (badge && shown != null && total > shown) {
      badge.textContent = previewBadgeText(shown, total);
    }
    // Sorted / filtered windows now come from the preview rows: refetch with its row count.
    if (vt && vt.remote && shown != null) {
      vt.remote.total = shown;
      vt.resetRemote();
    }
    // The badges count the whole table; their filter now reaches the preview only.
    if (shown != null && total > shown) {
      el.querySelectorAll('.sideview-na-badge:not([data-na-first])').forEach(function (b) {
        var title = b.getAttribute('title');
        if (/preview rows only$/.test(title)) return;
        var colName = b.closest('th').dataset.colName;
        b.setAttribute('data-na-first', String(shown));
        b.setAttribute('title', title + naFirstNote(shown));
        b.setAttribute('aria-label', naLabel(parseInt(title, 10), colName, shown));
      });
    }
    // The data model takes no key from a check on this card, also from one made before the link was lost.
    this.syncTableMeta();
    this.scheduleSnapshot();
    // Checks still waiting on the whole table are answered from the preview, and say so.
    this.renderPipeline();
    this.renderJoinCheck();
    this.renderInspector();
    // the list view's heading names the basis
    if (this.listView && el.dataset.cardName !== undefined) this.listView.renderTable(meta.name);
  };

  /**
   * Page rows from the R session when the card holds more rows than the HTML
   * preview (data-total-rows), so sort/filter/scroll cover the full data.
   */
  SideviewEngine.prototype.attachRemoteRows = function (cardEl, cardId, cardName, vTable) {
    var self = this;
    var total = parseInt(cardEl.dataset ? cardEl.dataset.totalRows : '', 10);
    // Shiny.setInputValue only appears once the session connects, which is
    // after this runs; requests made before then are retried.
    var hasShiny = this.hasR();
    if (!hasShiny || isNaN(total) || total <= vTable.totalRows) return;
    vTable.onRemoteCount = function (count, fullTotal) {
      var f = vTable.currentFilter;
      if (f) {
        var what = f.colName === null ? global.SideviewPipeline.sayFilter({ op: f.operator }) : f.colName;
        self.showToast('Filtered ' + what + ' (' + count.toLocaleString() + '/' + fullTotal.toLocaleString() + ' rows)', 'success');
      }
    };
    vTable.enableRemote(cardId, total, function (req) {
      return self.send('sideview_rows_request', req);
    });
  };

  /**
   * Synchronized vertical scroll handler for linked table pairs
   */
  SideviewEngine.prototype.setupScrollSync = function (cardMeta) {
    var self = this;
    var syncBtn = cardMeta.element.querySelector('[data-action="sync-scroll"]');
    var body = cardMeta.body;
    if (!body) return;

    if (syncBtn) {
      syncBtn.addEventListener('click', function () {
        if (self.syncScrollCards.has(cardMeta.id)) {
          self.syncScrollCards.delete(cardMeta.id);
          syncBtn.classList.remove('active');
        } else {
          self.syncScrollCards.add(cardMeta.id);
          syncBtn.classList.add('active');
        }
      });
    }

    body.addEventListener('scroll', function () {
      self.scheduleConnectorUpdate();
      if (self.isSyncingScroll || !self.syncScrollCards.has(cardMeta.id)) return;
      if (self.syncScrollCards.size < 2) return;

      // Vertical scroll ratio
      var maxScrollY = body.scrollHeight - body.clientHeight;
      var scrollRatioY = maxScrollY > 0 ? (body.scrollTop / maxScrollY) : 0;

      // Horizontal row/column scroll ratio
      var maxScrollX = body.scrollWidth - body.clientWidth;
      var scrollRatioX = maxScrollX > 0 ? (body.scrollLeft / maxScrollX) : 0;

      self.isSyncingScroll = true;
      self.syncScrollCards.forEach(function (otherId) {
        if (otherId === cardMeta.id) return;
        var other = self.cards.get(otherId);
        if (other && other.body) {
          // Synchronize vertical position
          if (maxScrollY > 0) {
            var otherMaxY = other.body.scrollHeight - other.body.clientHeight;
            if (otherMaxY > 0) {
              var targetTop = scrollRatioY * otherMaxY;
              if (Math.abs(other.body.scrollTop - targetTop) > 1) {
                other.body.scrollTop = targetTop;
              }
            }
          }
          // Synchronize horizontal row/column position
          if (maxScrollX > 0) {
            var otherMaxX = other.body.scrollWidth - other.body.clientWidth;
            if (otherMaxX > 0) {
              var targetLeft = scrollRatioX * otherMaxX;
              if (Math.abs(other.body.scrollLeft - targetLeft) > 1) {
                other.body.scrollLeft = targetLeft;
              }
            }
          }
        }
      });
      requestAnimationFrame(function () {
        self.isSyncingScroll = false;
      });
    });
  };

  /**
   * Field click-to-connect field mapping with SVG bezier curves
   */

  // The join a click-to-connect creates (sv-access.js joins by keyboard with the same type).
  SideviewEngine.prototype.CLICK_JOIN_TYPE = 'left_join';
  
  SideviewEngine.prototype.findPortElement = function (tableName, colName) {
    if (!tableName || !colName) return null;
    var card = this.container.querySelector('[data-card-name="' + cssEscape(tableName) + '"]') ||
               this.container.querySelector('[data-card-id="' + cssEscape(tableName) + '"]');
    if (!card) return null;
    return card.querySelector('.sideview-col-port[data-col-name="' + cssEscape(colName) + '"]');
  };

  SideviewEngine.prototype.requestSuggestedMappings = function (minConfidence) {
    this.send('request_suggested_mappings', {
      min_confidence: typeof minConfidence === 'number' ? minConfidence : 0.70
    });
  };

  SideviewEngine.prototype.clearSuggestedSplines = function () {
    if (this.suggestedConnections && this.suggestedConnections.length > 0) {
      this.suggestedConnections.forEach(function (conn) {
        if (conn.path && conn.path.parentNode) {
          conn.path.parentNode.removeChild(conn.path);
        }
      });
    }
    this.suggestedConnections = [];
    // cleared on purpose (Hide, Escape, a new set of lines): later keys must not bring them back
    this._dmDropped = false;
    if (this.svg) {
      var oldSuggested = this.svg.querySelectorAll('.sideview-spline-suggested');
      for (var i = 0; i < oldSuggested.length; i++) {
        if (oldSuggested[i].parentNode) oldSuggested[i].parentNode.removeChild(oldSuggested[i]);
      }
    }
    this.suggestionsChanged();
  };

  /** After suggested paths went away or arrived: drop dead hit paths and relabel the toolbar button. */
  SideviewEngine.prototype.suggestionsChanged = function () {
    pruneHitPaths(this);
    this.updateSuggestButton();
  };

  /** 'Hide suggestions' while any are drawn; else 'Show keys' while a dm's keys can be drawn again. */
  SideviewEngine.prototype.updateSuggestButton = function () {
    var btn = this.container.querySelector('[data-action="toggle-suggestions"]');
    if (!btn) return;
    var drawn = !!(this.suggestedConnections && this.suggestedConnections.length);
    var again = false;
    if (!drawn && this.dmRows && this.dmRows.length && this.cards) {
      var tables = (this.pipeline && this.pipeline.tables) || {};
      this.cards.forEach(function (card) {
        if (tables[card.name] && tables[card.name].dm) again = true;
      });
    }
    btn.hidden = !(drawn || again);
    var label = drawn ? 'Hide suggestions' : 'Show keys';
    if (btn.textContent !== label) btn.textContent = label;
  };

  // ---- a dm's keys ----------------------------------------------------------

  var DM_REFUSAL = 'These tables already have a join. The other key stays in the dm export.';

  /** A set of key pairs [{left, right}] as one comparable string. */
  function pairSetSig(pairs) {
    var seen = {};
    pairs.forEach(function (p) { seen[JSON.stringify([p.left, p.right])] = true; });
    return Object.keys(seen).sort().join('|');
  }

  /** The joins between two tables, each as the signature of its key pairs read from "from" to "to":
   *  one for each join step (either direction) and one for the canvas connections. */
  SideviewEngine.prototype.joinSigsBetween = function (from, to) {
    var sigs = [];
    (this.pipeline.steps || []).forEach(function (s) {
      if (s.kind !== 'join' || !s.by || !s.by.length) return;
      if (s.table === from && s.right === to) sigs.push(pairSetSig(s.by));
      else if (s.table === to && s.right === from) {
        sigs.push(pairSetSig(s.by.map(function (p) { return { left: p.right, right: p.left }; })));
      }
    });
    var wired = [];
    (this.connections || []).forEach(function (c) {
      if (c.fromTable === from && c.toTable === to) wired.push({ left: c.fromCol, right: c.toCol });
      else if (c.fromTable === to && c.toTable === from) wired.push({ left: c.toCol, right: c.fromCol });
    });
    if (wired.length) sigs.push(pairSetSig(wired));
    return sigs;
  };

  /** True when the two tables have a join on other keys: a dm's key must not be added to it. */
  SideviewEngine.prototype.dmKeyRefused = function (from, to, pairs) {
    var sig = pairSetSig(pairs);
    return this.joinSigsBetween(from, to).some(function (s) { return s !== sig; });
  };

  /** True when the two tables are already joined on exactly these keys. */
  SideviewEngine.prototype.dmKeyJoined = function (from, to, pairs) {
    return this.joinSigsBetween(from, to).indexOf(pairSetSig(pairs)) >= 0;
  };

  SideviewEngine.prototype.refuseDmKey = function () {
    this.showToast(DM_REFUSAL, 'warning');
  };

  /** Draws one dashed group for each stored key; returns the child table of each group drawn. */
  SideviewEngine.prototype.drawDmGroups = function () {
    var self = this;
    var groups = {};
    var order = [];
    this.dmRows.forEach(function (c) {
      if (!c || !c.group) return;
      if (!groups[c.group]) { groups[c.group] = []; order.push(c.group); }
      groups[c.group].push(c);
    });
    var drawn = [];
    order.forEach(function (g) {
      var child = self.renderSuggestedGroup(g, groups[g]);
      if (child) drawn.push(child);
    });
    return drawn;
  };

  /** Store a dm's keys and draw them; "announce" adds the toast. */
  SideviewEngine.prototype.showDmSuggestions = function (rows, announce) {
    var self = this;
    this.dmRows = asArray(rows);
    this.clearSuggestedSplines();
    this._dmHiddenByUser = false;
    var drawn = this.drawDmGroups();
    this.suggestionsChanged();
    this.updateConnectors();
    this.listHook('onSuggested', { candidates: this.dmRows });
    if (!announce || !drawn.length) return;
    var info = (this.pipeline.tables || {})[drawn[0]];
    var expr = info && info.dm && info.dm.expr;
    this.showToast((expr ? expr + ': ' : '') + (drawn.length === 1
      ? '1 key from the dm is drawn as a dashed line. Click it to add it as a join.'
      : drawn.length + ' keys from the dm are drawn as dashed lines. Click one to add it as a join.'),
      'info', 'dm-keys', { action: { label: 'Hide suggestions', run: function () { self.hideSuggestions(); } } });
  };

  /** New rows for a dm's keys: the canvas redraws, with no toast, only if some are drawn now or the
   *  card changes sent ahead of the rows took drawn ones away. */
  SideviewEngine.prototype.updateDmSuggestions = function (rows) {
    this.dmRows = asArray(rows);
    // the list view holds its own copy of the keys, whatever the canvas is drawing
    this.listHook('replaceDm', this.dmRows);
    var dm = [];
    var other = [];
    this.suggestedConnections.forEach(function (s) { (s.dm ? dm : other).push(s); });
    if (!dm.length && !this._dmDropped) { this.updateSuggestButton(); return; }
    this._dmDropped = false;
    dm.forEach(function (s) { if (s.path && s.path.parentNode) s.path.parentNode.removeChild(s.path); });
    this.suggestedConnections = other;
    this.drawDmGroups();
    this.suggestionsChanged();
    this.updateConnectors();
  };

  /** The widget's keys wait until the cards have been laid out (a widget can start hidden). */
  SideviewEngine.prototype.drawPendingDm = function () {
    if (!this._pendingDm || (this._needsInitialLayout && this.view !== 'list')) return;
    var rows = this._pendingDm;
    this._pendingDm = null;
    this.showDmSuggestions(rows, true);
  };

  SideviewEngine.prototype.hideSuggestions = function () {
    this.dismissToast('dm-keys');
    this.clearSuggestedSplines();
    this._dmHiddenByUser = true;
  };

  /** Undo or redo took a join away: draw the dm's key again (it is a suggestion once more), unless the
   *  user hid the suggestions on purpose. Keys that are joined are not drawn. */
  SideviewEngine.prototype.redrawDmKeysAfterUndo = function () {
    if (this._dmHiddenByUser || !this.dmRows || !this.dmRows.length) return;
    this.showDmSuggestions(this.dmRows, false);
  };

  /** Draw the dm's keys that are not joined yet. */
  SideviewEngine.prototype.showKeys = function () {
    this.showDmSuggestions(this.dmRows, false);
    if (!this.suggestedConnections.length) this.showToast('No suggested joins found', 'info');
  };

  // The connection a drawn suggestion becomes, on the ports its entry holds.
  function suggestedJoin(s) {
    var c1 = s.fromElement.closest('.sideview-card');
    var c2 = s.toElement.closest('.sideview-card');
    return {
      fromCard: c1 ? c1.dataset.cardId : s.fromTable,
      fromTable: s.fromTable,
      fromCol: s.fromCol,
      fromElement: s.fromElement,
      toCard: c2 ? c2.dataset.cardId : s.toTable,
      toTable: s.toTable,
      toCol: s.toCol,
      toElement: s.toElement,
      type: 'left_join'
    };
  }

  SideviewEngine.prototype.renderSuggestedSplines = function (suggestions) {
    var self = this;
    this.clearSuggestedSplines();
    if (!suggestions) return;

    var candidates = [];
    if (Array.isArray(suggestions)) {
      candidates = suggestions;
    } else if (suggestions && Array.isArray(suggestions.candidates)) {
      candidates = suggestions.candidates;
    } else if (suggestions && Array.isArray(suggestions.data)) {
      candidates = suggestions.data;
    }

    if (!candidates || candidates.length === 0) {
      this.showToast('No suggested joins found', 'info');
      return;
    }

    // Auto Map compares the rows on the canvas: for a lazy card, its preview only.
    var names = [];
    candidates.forEach(function (c) {
      [c.from_table || c.fromTable || c.table1, c.to_table || c.toTable || c.table2].forEach(function (n) {
        if (n && names.indexOf(n) < 0) names.push(n);
      });
    });
    var mapNote = basisNoteText(previewParts(self, names));
    if (mapNote) self.showToast('Suggested joins: ' + mapNote.charAt(0).toLowerCase() + mapNote.slice(1) + '.', 'info');

    // Rule rows (a `group`, e.g. "cdisc:adae~ae") are drawn and accepted as one key set.
    var groups = {};
    var groupOrder = [];
    var heuristic = [];
    candidates.forEach(function (c) {
      if (c && c.group) {
        if (!groups[c.group]) { groups[c.group] = []; groupOrder.push(c.group); }
        groups[c.group].push(c);
      } else {
        heuristic.push(c);
      }
    });
    groupOrder.forEach(function (g) { self.renderSuggestedGroup(g, groups[g]); });

    heuristic.forEach(function (c) {
      var fromTable = c.from_table || c.fromTable || c.table1;
      var fromCol = c.from_col || c.fromCol || c.col1;
      var toTable = c.to_table || c.toTable || c.table2;
      var toCol = c.to_col || c.toCol || c.col2;
      var confidence = c.confidence !== undefined ? c.confidence : 0.8;
      var reason = c.reason || '';

      if (!fromTable || !fromCol || !toTable || !toCol) return;

      var alreadyConnected = self.connections.some(function (conn) {
        return (conn.fromTable === fromTable && conn.fromCol === fromCol &&
                conn.toTable === toTable && conn.toCol === toCol) ||
               (conn.fromTable === toTable && conn.fromCol === toCol &&
                conn.toTable === fromTable && conn.toCol === fromCol);
      });
      if (alreadyConnected) return;

      var p1 = self.findPortElement(fromTable, fromCol);
      var p2 = self.findPortElement(toTable, toCol);
      if (!p1 || !p2) return;

      var path = document.createElementNS('http://www.w3.org/2000/svg', 'path');
      path.setAttribute('class', 'sideview-connector-path sideview-spline-suggested dashMove');
      path.dataset.suggested = 'true';
      path.setAttribute('marker-end', 'url(#' + self.markerId('hollow') + ')');
      path.dataset.fromTable = fromTable;
      path.dataset.fromCol = fromCol;
      path.dataset.toTable = toTable;
      path.dataset.toCol = toCol;
      path.dataset.confidence = String(confidence);

      var confPct = Math.round(confidence * 100);
      var pairNote = basisNoteText(previewParts(self, [fromTable, toTable]));
      if (pairNote) path.dataset.basis = 'preview';
      var titleEl = document.createElementNS('http://www.w3.org/2000/svg', 'title');
      titleEl.textContent = 'Suggested join: ' + fromTable + '.' + fromCol + ' ↔ ' + toTable + '.' + toCol +
        ' (' + confPct + '% confidence)' + (reason ? ' - ' + reason : '') +
        (pairNote ? '\n' + pairNote : '') + '\nClick to accept';
      path.appendChild(titleEl);

      path.addEventListener('click', function (e) {
        e.stopPropagation();
        e.preventDefault();

        var sIdx = self.suggestedConnections.findIndex(function (s) { return s.path === path; });
        if (sIdx === -1) return;
        // the ports the entry holds now: replaceCard() moves them to the card's new columns
        var live = self.suggestedConnections.splice(sIdx, 1)[0];
        if (path.parentNode) {
          path.parentNode.removeChild(path);
        }
        self.suggestionsChanged();
        self.addConnection(suggestedJoin(live));

        self.showToast('Accepted suggested mapping: ' + fromCol + ' ↔ ' + toCol + ' (' + confPct + '%)', 'success');
      });

      self.svg.appendChild(path);
      attachHitPath(self, path);

      self.suggestedConnections.push({
        path: path,
        fromTable: fromTable,
        fromCol: fromCol,
        fromElement: p1,
        toTable: toTable,
        toCol: toCol,
        toElement: p2,
        confidence: confidence,
        reason: reason
      });
    });

    self.updateConnectors();
  };

  var CDISC_KIND_LABELS = {
    trace: 'ADaM to SDTM trace',
    subject: 'subject key',
    visit: 'visit key'
  };

  // One CDISC key set or one dm foreign key: a dashed path per key pair, accepted together as a single
  // join. Returns the child (from) table when the group was drawn.
  SideviewEngine.prototype.renderSuggestedGroup = function (groupId, rows) {
    var self = this;
    var pairs = [];
    rows.forEach(function (c) {
      var ft = c.from_table || c.fromTable || c.table1;
      var fc = c.from_col || c.fromCol || c.col1;
      var tt = c.to_table || c.toTable || c.table2;
      var tc = c.to_col || c.toCol || c.col2;
      if (ft && fc && tt && tc) pairs.push({ fromTable: ft, fromCol: fc, toTable: tt, toCol: tc });
    });
    if (!pairs.length) return;

    var fromTable = pairs[0].fromTable;
    var toTable = pairs[0].toTable;
    pairs = pairs.filter(function (p) { return p.fromTable === fromTable && p.toTable === toTable; });
    // a SUPP-- group (from the SUPP card to its parent) is a merge, not a join
    var isSupp = rows[0].kind === 'supp';
    // a dm group is one foreign key: drawn or left out whole
    var isDm = rows[0].kind === 'dm';
    var asBy = function (list) {
      return list.map(function (p) { return { left: p.fromCol, right: p.toCol }; });
    };
    if (isDm && self.dmKeyJoined(fromTable, toTable, asBy(pairs))) return;

    // Keys already connected (either direction) are not offered again.
    pairs = pairs.filter(function (p) {
      return isSupp || isDm || !self.connections.some(function (conn) {
        return (conn.fromTable === p.fromTable && conn.fromCol === p.fromCol &&
                conn.toTable === p.toTable && conn.toCol === p.toCol) ||
               (conn.fromTable === p.toTable && conn.fromCol === p.toCol &&
                conn.toTable === p.fromTable && conn.toCol === p.fromCol);
      });
    });
    if (!pairs.length) return;

    // An existing join in the opposite direction decides: the new keys follow it.
    var opposite = !isSupp && !isDm && (self.connections.some(function (conn) {
      return conn.fromTable === toTable && conn.toTable === fromTable;
    }) || (self.pipeline.steps || []).some(function (s) {
      return s.kind === 'join' && s.table === toTable && s.right === fromTable;
    }));
    if (opposite) {
      var t = fromTable; fromTable = toTable; toTable = t;
      pairs = pairs.map(function (p) {
        return { fromTable: p.toTable, fromCol: p.toCol, toTable: p.fromTable, toCol: p.fromCol };
      });
    }

    var resolved = [];
    for (var i = 0; i < pairs.length; i++) {
      var p1 = self.findPortElement(pairs[i].fromTable, pairs[i].fromCol);
      var p2 = self.findPortElement(pairs[i].toTable, pairs[i].toCol);
      if (!p1 || !p2) {
        if (typeof console !== 'undefined' && console.warn) {
          console.warn('[Sideview] suggested group "' + groupId + '" dropped: no port for ' +
            (!p1 ? pairs[i].fromTable + '.' + pairs[i].fromCol : pairs[i].toTable + '.' + pairs[i].toCol));
        }
        return;
      }
      resolved.push({ pair: pairs[i], p1: p1, p2: p2 });
    }

    var kind = rows[0].kind || null;
    var cols = pairs.map(function (p) {
      return p.fromCol === p.toCol ? p.fromCol : p.fromCol + '=' + p.toCol;
    }).join(', ');
    var titleText = isDm
      ? 'Suggested join from the dm: ' + fromTable + ' to ' + toTable + ' by ' + cols + '. Click to accept'
      : isSupp
      ? 'Suggested CDISC merge: ' + fromTable + ' into ' + toTable + ' (one column per QNAM). Click to merge'
      : 'Suggested CDISC join: ' + fromTable + ' to ' + toTable + ' by ' + cols +
        (kind && CDISC_KIND_LABELS[kind] ? ' (' + CDISC_KIND_LABELS[kind] + ')' : '') +
        '. Click to accept';

    var members = [];
    var accepted = false;

    function accept(e) {
      if (e) { e.stopPropagation(); e.preventDefault(); }
      if (accepted) return;
      // refused before anything changes: the paths stay and nothing is added to undo
      if (isDm && self.dmKeyRefused(fromTable, toTable, asBy(pairs))) {
        self.refuseDmKey();
        return;
      }
      accepted = true;
      // the entries, not what was resolved when drawn: replaceCard() moves their ports
      var live = self.suggestedConnections.filter(function (s) { return members.indexOf(s.path) >= 0; });
      members.forEach(function (m) {
        if (m.parentNode) m.parentNode.removeChild(m);
      });
      self.suggestedConnections = self.suggestedConnections.filter(function (s) {
        return members.indexOf(s.path) < 0;
      });
      self.suggestionsChanged();
      if (isSupp) {
        // the merge check decides; its reply adds the supp step (never a join)
        self.mergeSupp(fromTable, toTable, null);
        return;
      }
      // a path left over from before the same join was added some other way
      if (isDm && self.dmKeyJoined(fromTable, toTable, asBy(pairs))) return;
      if (!live.length) return;
      self.addConnections(live.map(suggestedJoin));
      self.showToast((isDm ? 'Accepted join from the dm: ' : 'Accepted CDISC join: ') +
        fromTable + ' to ' + toTable + ' by ' + cols, 'success');
    }

    resolved.forEach(function (r) {
      var path = document.createElementNS('http://www.w3.org/2000/svg', 'path');
      path.setAttribute('class',
        'sideview-connector-path sideview-spline-suggested sideview-spline-suggested-cdisc dashMove');
      path.dataset.suggested = 'true';
      path.setAttribute('marker-end', 'url(#' + self.markerId('hollow') + ')');
      path.dataset.group = groupId;
      if (kind) path.dataset.kind = kind;
      path.dataset.fromTable = r.pair.fromTable;
      path.dataset.fromCol = r.pair.fromCol;
      path.dataset.toTable = r.pair.toTable;
      path.dataset.toCol = r.pair.toCol;
      path.dataset.confidence = '1';
      var titleEl = document.createElementNS('http://www.w3.org/2000/svg', 'title');
      titleEl.textContent = titleText;
      path.appendChild(titleEl);
      path.addEventListener('click', accept);
      self.svg.appendChild(path);
      attachHitPath(self, path);
      members.push(path);
      self.suggestedConnections.push({
        path: path,
        group: groupId,
        fromTable: r.pair.fromTable,
        fromCol: r.pair.fromCol,
        fromElement: r.p1,
        toTable: r.pair.toTable,
        toCol: r.pair.toCol,
        toElement: r.p2,
        confidence: 1,
        dm: isDm,
        reason: isDm ? 'dm foreign key' : 'CDISC rule'
      });
    });
    return fromTable;
  };

  /** Marker ids are per engine so two canvases on one page never share a <marker>. */
  SideviewEngine.prototype.markerId = function (kind) {
    return 'sv-mk-' + this._engSeq + '-' + kind;
  };

  /** One solid (accepted) and one hollow (suggested) arrowhead in the connector svg. Their shapes are
   *  hidden by CSS and shown only under .sv-access and forced-colors, so the default canvas is unchanged. */
  SideviewEngine.prototype.ensureMarkerDefs = function () {
    if (!this.svg || this.svg.querySelector('defs.sideview-marker-defs')) return;
    var NS = 'http://www.w3.org/2000/svg';
    var defs = document.createElementNS(NS, 'defs');
    defs.setAttribute('class', 'sideview-marker-defs');
    ['solid', 'hollow'].forEach(function (kind) {
      var m = document.createElementNS(NS, 'marker');
      m.setAttribute('id', this.markerId(kind));
      m.setAttribute('viewBox', '0 0 14 14');
      m.setAttribute('refX', '12');
      m.setAttribute('refY', '7');
      m.setAttribute('markerWidth', '14');
      m.setAttribute('markerHeight', '14');
      m.setAttribute('markerUnits', 'userSpaceOnUse');
      m.setAttribute('orient', 'auto');
      var shape = document.createElementNS(NS, 'path');
      shape.setAttribute('d', 'M1,1 L13,7 L1,13 Z');
      shape.setAttribute('class', 'sideview-marker-shape sideview-marker-' + kind);
      m.appendChild(shape);
      defs.appendChild(m);
    }, this);
    this.svg.insertBefore(defs, this.svg.firstChild);
  };

  /** The dash pattern of a new join: the lowest of 0..5 that no live join uses. With nothing removed that
   *  is join order; state restore re-adds joins in saved order, so it reproduces the saved patterns. More
   *  than six live joins wrap by the number of live connections. */
  SideviewEngine.prototype.nextJoinPattern = function () {
    var used = {}, live = this.connections || [];
    for (var i = 0; i < live.length; i++) {
      var pv = live[i].path && live[i].path.dataset ? live[i].path.dataset.svPat : null;
      if (pv !== null && pv !== undefined) used[pv] = true;
    }
    for (var n = 0; n < 6; n++) if (!used[n]) return n;
    return live.length % 6;
  };

  SideviewEngine.prototype.decorateAccepted = function (path, pat) {
    path.dataset.svPat = String(pat);
    path.setAttribute('marker-end', 'url(#' + this.markerId('solid') + ')');
  };

  /** Several connections that belong together (a CDISC key set): one undo step, one
   *  `column_mapped` per key. Each item is shaped like addConnection's connData. */
  SideviewEngine.prototype.addConnections = function (list) {
    var self = this;
    if (!list || !list.length) return;
    var pat = this.nextJoinPattern();  // one pattern for the whole key set
    list.forEach(function (connData) {
      self._connSeq = (self._connSeq || 0) + 1;
      var connId = 'conn_' + Date.now() + '_' + self._connSeq;
      var path = document.createElementNS('http://www.w3.org/2000/svg', 'path');
      path.setAttribute('class', 'sideview-connector-path');
      path.dataset.connId = connId;
      self.decorateAccepted(path, pat);
      var titleEl = document.createElementNS('http://www.w3.org/2000/svg', 'title');
      titleEl.textContent = 'Click to disconnect ' + connData.fromCol + ' ↔ ' + connData.toCol;
      path.appendChild(titleEl);
      self.svg.appendChild(path);
      attachHitPath(self, path);
      self.connections.push(Object.assign({ id: connId, path: path }, connData));
    });
    this.updateConnectors();

    this.joinCheckStepId = null;
    var first = list[0];
    var type = first.type || 'left_join';
    this.pipeline.addJoinKeys(first.fromTable, first.toTable, list.map(function (c) {
      return { left: c.fromCol, right: c.toCol };
    }), type);

    list.forEach(function (c) {
      self.send('column_mapped', {
        from_table: c.fromTable,
        from_col: c.fromCol,
        to_table: c.toTable,
        to_col: c.toCol,
        join_type: c.type || type
      });
    });
  };

  SideviewEngine.prototype.addConnection = function (connData) {
    var self = this;
    this._connSeq = (this._connSeq || 0) + 1;
    var connId = 'conn_' + Date.now() + '_' + this._connSeq;

    var path = document.createElementNS('http://www.w3.org/2000/svg', 'path');
    path.setAttribute('class', 'sideview-connector-path');
    path.dataset.connId = connId;
    this.decorateAccepted(path, this.nextJoinPattern());

    var titleEl = document.createElementNS('http://www.w3.org/2000/svg', 'title');
    titleEl.textContent = 'Click to disconnect ' + connData.fromCol + ' ↔ ' + connData.toCol;
    path.appendChild(titleEl);

    this.svg.appendChild(path);
    attachHitPath(this, path);

    var connection = Object.assign({ id: connId, path: path }, connData);
    this.connections.push(connection);

    this.updateConnectors();

    // Connections between the same two tables merge into one multi-key join,
    // and the join check then shows the newest join.
    this.joinCheckStepId = null;
    this.pipeline.addJoinKey(connData.fromTable, connData.toTable,
      connData.fromCol, connData.toCol, connData.type || 'left_join');

    self.send('column_mapped', {
      from_table: connData.fromTable,
      from_col: connData.fromCol,
      to_table: connData.toTable,
      to_col: connData.toCol,
      join_type: connData.type || 'left_join'
    });
  };

  // ---- derived cards: the rows behind a check count, as a card (D1) ---------------------------------
  // R builds the card (derive_request -> sideview_card_add, carrying `derived`); the browser keeps the derive
  // step that writes it. reconcileDerived() is the one place that keeps cards and steps in line.

  function stableJson(v) {
    if (v === null || v === undefined) return 'null';
    if (Array.isArray(v)) return '[' + v.map(stableJson).join(',') + ']';
    if (typeof v === 'object') {
      return '{' + Object.keys(v).sort().filter(function (k) { return v[k] !== undefined && v[k] !== null; })
        .map(function (k) { return JSON.stringify(k) + ':' + stableJson(v[k]); }).join(',') + '}';
    }
    return JSON.stringify(v);
  }

  // A stack's fixes in one order (the order they were ticked in does not make another table).
  function sortedFixes(fixes) {
    var k = function (f) { return f ? JSON.stringify([String(f.action), String(f.column), String(f.to)]) : ''; };
    return asArray(fixes).slice().sort(function (a, b) { return k(a) < k(b) ? -1 : k(a) > k(b) ? 1 : 0; });
  }

  // The args that make two derived tables the same one: side, RDOMAIN, key pairs, the rule, the column of a
  // missing-rows table, a stack's fixes and its id column (R stores the default id column, source, which a request
  // leaves out).
  function deriveArgsKey(args) {
    args = args || {};
    // a join's pairs are {x, y}; a compare's key is a list of plain column names
    var by = asArray(args.by).map(function (p) {
      if (typeof p === 'string') return p;
      return p ? String(p.x) + '\u0001' + String(p.y) : '';
    });
    var idCol = args.id_col && String(args.id_col) !== 'source' ? String(args.id_col) : null;
    return JSON.stringify([args.side || null, args.rdomain || null, by, stableJson(args.rule),
      stableJson(asArray(args.fixes).length ? sortedFixes(args.fixes) : null), idCol, args.na_never === true,
      args.col || null]);
  }

  /** The name of a derived card that already holds what `rec` ({op, inputs, args}) would build, or null. */
  SideviewEngine.prototype.derivedCardFor = function (rec) {
    var self = this;
    var ins = asArray(rec.inputs).map(String).join('\u0001');
    var key = deriveArgsKey(rec.args);
    var made = this._deriveSig[JSON.stringify([rec.op, asArray(rec.inputs).map(String), stableJson(rec.args)])];
    if (made && this.cardMetaByName(made)) return made;
    var found = null;
    this.pipeline.steps.forEach(function (s) {
      if (found || s.kind !== 'derive' || s.op !== rec.op) return;
      if (asArray(s.inputs).map(String).join('\u0001') !== ins || deriveArgsKey(s.args) !== key) return;
      if (self.cardMetaByName(s.table)) found = s.table;
    });
    return found;
  };

  var DERIVE_PENDING_MS = 30000;

  /**
   * A request R never answers (it drops a malformed one without a reply) would wait for ever and block the same
   * request: pending entries older than 30 s are dropped by a timer that runs only while some are pending.
   */
  SideviewEngine.prototype.sweepDerivePending = function () {
    var self = this;
    if (this._derivePendTimer) return;
    this._derivePendTimer = setInterval(function () {
      var now = Date.now();
      Object.keys(self.derivePending).forEach(function (k) {
        if (now - (self.derivePending[k].t || 0) > DERIVE_PENDING_MS) delete self.derivePending[k];
      });
      if (!Object.keys(self.derivePending).length) { clearInterval(self._derivePendTimer); self._derivePendTimer = null; }
    }, 5000);
  };

  /**
   * Open the rows behind a check count as a card: zoom to the card when it is already on the canvas
   * (never a second one), else ask R. The card, when it comes, brings the derive step with it.
   */
  SideviewEngine.prototype.requestDerive = function (offer) {
    var self = this;
    if (!offer || typeof offer.op !== 'string' || !Array.isArray(offer.inputs)) return false;
    var rec = { op: offer.op, inputs: offer.inputs.map(String), args: offer.args || {} };
    var have = this.derivedCardFor(rec);
    if (have) {
      var m = this.cardMetaByName(have);
      this.zoomToCard(m.element);
      this.announce('Table ' + have + ' is already on the canvas.');
      return true;
    }
    var sig = JSON.stringify([rec.op, rec.inputs, stableJson(rec.args)]);
    var waiting = Object.keys(this.derivePending).some(function (k) { return self.derivePending[k].sig === sig; });
    if (waiting) return true;
    this._deriveSeq += 1;
    var id = 'dv' + this._deriveSeq + '_' + Date.now().toString(36);
    this.derivePending[id] = { op: rec.op, inputs: rec.inputs, args: rec.args, sig: sig, offer: true, t: Date.now() };
    this.sweepDerivePending();
    if (!this.send('derive_request', { id: id, op: rec.op, inputs: rec.inputs, args: rec.args })) {
      delete this.derivePending[id];
      this.showToast('The R session is not connected.', 'warning');
      return false;
    }
    return true;
  };

  /** The buttons of a check report, one per offer; the offers stay in a per-render map, not in the DOM. */
  SideviewEngine.prototype.deriveOffersHtml = function (offers) {
    var self = this;
    if (!Array.isArray(offers)) return '';
    var n = 0;
    var items = offers.filter(function (o) {
      return o && typeof o.op === 'string' && Array.isArray(o.inputs) && typeof o.label === 'string';
    }).map(function (o) {
      n += 1;
      var id = 'o' + n;
      self._deriveOffers[id] = o;
      return '<button type="button" class="sideview-derive-btn" data-action="derive-open" data-offer-id="' + id + '">' +
        escapeHtml(o.label) + '</button>';
    });
    if (!items.length) return '';
    return '<div class="sideview-derive-offers" role="group" aria-label="Open the rows behind these counts as a card">' +
      items.join('') + '</div>';
  };

  var DERIVE_GAP = 24;

  /**
   * A top-left for a card of w x h next to `anchor` (a card meta): the nearest spot, to the right first, that
   * overlaps no other card. `selfEl` is left out of the test.
   */
  SideviewEngine.prototype.freeSpotNear = function (anchor, w, h, selfEl) {
    var self = this;
    var rects = [];
    this.cards.forEach(function (m) {
      var el = m.element;
      if (!el || el === selfEl) return;
      var hg = self._hiddenGeom && self._hiddenGeom[m.id];
      var l = parseFloat(el.style.left) || 0, t = parseFloat(el.style.top) || 0;
      rects.push({ l: l, t: t, r: l + (el.offsetWidth || (hg && hg.w) || 340), b: t + (el.offsetHeight || (hg && hg.h) || 260) });
    });
    var free = function (x, y) {
      for (var i = 0; i < rects.length; i++) {
        var r = rects[i];
        if (x < r.r + DERIVE_GAP && x + w + DERIVE_GAP > r.l && y < r.b + DERIVE_GAP && y + h + DERIVE_GAP > r.t) return false;
      }
      return true;
    };
    var ael = anchor && anchor.element;
    var al = ael ? (parseFloat(ael.style.left) || 0) : 40;
    var at = ael ? (parseFloat(ael.style.top) || 0) : 60;
    var ar = ael ? al + (ael.offsetWidth || 340) : 40;
    var px = ar + DERIVE_GAP, py = at;
    var step = 40;
    for (var k = 0; k <= 80; k++) {
      var ring = [];
      for (var dx = -k; dx <= k; dx++) {
        for (var dy = -k; dy <= k; dy++) {
          if (Math.max(Math.abs(dx), Math.abs(dy)) !== k) continue;
          var x = px + dx * step, y = py + dy * step;
          if (x < 0 || y < 0) continue;
          ring.push({ x: x, y: y, d: dx * dx + dy * dy });
        }
      }
      ring.sort(function (a, b) { return a.d - b.d; });
      for (var i = 0; i < ring.length; i++) if (free(ring[i].x, ring[i].y)) return { x: ring[i].x, y: ring[i].y };
    }
    var right = 0;
    rects.forEach(function (r) { right = Math.max(right, r.r); });
    return { x: right + DERIVE_GAP, y: py };
  };

  /** Put a derived card where an opened state left it, else next to its first input where nothing overlaps. */
  SideviewEngine.prototype.placeDerivedCard = function (meta) {
    var el = meta.element;
    var geo = this._pendingGeo[meta.name];
    if (geo) {
      delete this._pendingGeo[meta.name];
      this.restoreCardGeometry(meta, geo);
      return;
    }
    var inputs = meta.derivedInputs || [];
    var anchor = inputs.length ? this.cardMetaByName(String(inputs[0])) : null;
    var spot = this.freeSpotNear(anchor, el.offsetWidth || 340, el.offsetHeight || 260, el);
    el.style.left = spot.x + 'px';
    el.style.top = spot.y + 'px';
    meta.x = spot.x;
    meta.y = spot.y;
    delete el.dataset.autoPlace;
  };

  /** Remove a derived card whose step is gone or not live, and tell R to forget what it holds for it. */
  SideviewEngine.prototype.dropDerivedCard = function (name) {
    if (!this.cardMetaByName(name)) return;
    this.removeCard(name);
    this._forgot[name] = Date.now();
    this.send('derive_forget', { name: name });
    this.announce('Table ' + name + ' removed.');
  };

  /**
   * Keep derived cards and derive steps in line (decision 6). A derived card with no live step goes (its input
   * was replaced or removed, or its step was undone); a live step with no card is asked of R (an opened
   * state, redo, the inputs coming back). One loop, and a flag keeps it from running inside itself.
   */
  SideviewEngine.prototype.reconcileDerived = function () {
    if (this._reconciling || this._annDestroyed || !this.pipeline) return;
    this._reconciling = true;
    try {
      var self = this;
      var p = this.pipeline;
      var sig = [];
      this.cards.forEach(function (m) { sig.push(m.id + ':' + m.name); });
      sig = sig.join('|');
      if (sig !== this._cardSig) { this._cardSig = sig; this._deriveFailed = {}; }
      for (var guard = 0; guard < 100; guard++) {
        var gone = null;
        this.cards.forEach(function (m) {
          if (gone || !m.element || !m.element.dataset || m.element.dataset.derived !== 'true') return;
          var any = p.steps.some(function (s) { return s.kind === 'derive' && s.table === m.name; });
          if (any) m.hadStep = true;
          if (m.hadStep && !p.deriveFor(m.name)) gone = m.name;
        });
        if (!gone) break;
        this.dropDerivedCard(gone);
      }
      if (!this._constructed || !this.hasR()) return;
      var delayed = false;
      p.steps.slice().forEach(function (s) {
        if (s.kind !== 'derive') return;
        var table = s.table;
        var ins = asArray(s.inputs).map(String);
        var present = ins.every(function (n) { return !!self.cardMetaByName(n); });
        // R removed this table (its input went, or it could not rebuild it): R will not build it again until an
        // input has left the canvas and come back, so no request goes out before that
        var rr = self._rRemoved[table];
        if (self.cardMetaByName(table)) { delete self._rRemoved[table]; return; }
        if (rr) {
          if (!present) { self._rRemoved[table] = 'seen'; return; }
          if (rr === true) return;
          delete self._rRemoved[table];
        }
        if (!p.deriveLive(s)) return;
        if (self._deriveFailed[table] || self._deriveSkip[table]) return;
        if (!present) return;
        if (Object.keys(self.derivePending).some(function (k) { return self.derivePending[k].table === table; })) return;
        // a card dropped a moment ago is forgotten by R in the same flush: ask again after it
        if (self._forgot[table] && Date.now() - self._forgot[table] < 250) { delayed = true; return; }
        self._deriveSeq += 1;
        var id = 'dv' + self._deriveSeq + '_' + Date.now().toString(36);
        self.derivePending[id] = { op: s.op, inputs: ins, args: s.args || {}, table: table, t: Date.now() };
        self.sweepDerivePending();
        if (!self.send('derive_request', { id: id, op: s.op, inputs: ins, args: s.args || {}, name: table })) {
          delete self.derivePending[id];
        }
      });
      if (delayed && !this._reconTimer) {
        this._reconTimer = setTimeout(function () {
          self._reconTimer = null;
          self.reconcileDerived();
        }, 300);
      }
    } finally {
      this._reconciling = false;
    }
  };

  // the derive ops whose step is written from R's plan, so a card R rebuilt refits its step's args
  var REFIT_DERIVE_OPS = { stack: 1, compare_added: 1, compare_removed: 1, compare_changed: 1 };

  /** A derived card came from R: its derive step (when this browser asked), its saved place, the announcement. */
  SideviewEngine.prototype.derivedArrived = function (data, pend, known) {
    var P = global.SideviewPipeline;
    var card = data.card;
    var name = String(card.name);
    var d = card.derived || {};
    delete this._deriveSkip[name];
    if (data.request_id !== undefined && data.request_id !== null) delete this.derivePending[String(data.request_id)];
    if (pend && pend.sig) this._deriveSig[pend.sig] = name;
    var has = this.pipeline.steps.some(function (s) { return s.kind === 'derive' && s.table === name; });
    if (pend && !has) {
      if (pend.offer) {
        this.pipeline.add(P.deriveStep(name, d.op || pend.op, asArray(d.inputs).length ? d.inputs : pend.inputs, d.args || pend.args), 'derive');
      } else {
        // asked for by a step that is gone since (undo, a cleared or opened workspace): the late card goes, no step comes back
        this.dropDerivedCard(name);
        return;
      }
    } else if (has && REFIT_DERIVE_OPS[d.op] && d.args && P) {
      // a stack or compare step from an opened state, rebuilt by R from the data as they are now: the step takes
      // R's plan, or $code() would be written from the saved one (a SUPP or join step keeps its args, as before)
      var dstep = this.pipeline.steps.filter(function (s) { return s.kind === 'derive' && s.table === name; })[0];
      if (dstep && dstep.op === d.op) {
        var fresh = P.deriveStep(name, d.op, asArray(d.inputs).length ? d.inputs : dstep.inputs, d.args);
        this.pipeline.refit(dstep.id, { inputs: fresh.inputs, args: fresh.args, key: fresh.key });
      }
    }
    var meta = this.cardMetaByName(name);
    if (meta && pend && pend.offer) {
      var self = this;
      requestAnimationFrame(function () { if (!self._annDestroyed && self.cardMetaByName(name) === meta) self.zoomToCard(meta.element); });
    }
    if (known && !pend) return;
    var n = card.dims && card.dims[0];
    var rows = n === undefined || n === null ? '' : ', ' + fmtCount(n) + (Number(n) === 1 ? ' row' : ' rows');
    this.announce('Table ' + name + ' added' + rows + '.');
  };

  /** R refused (or could not build) a derived card. */
  SideviewEngine.prototype.derivedFailed = function (data) {
    var id = data && data.id !== undefined && data.id !== null ? String(data.id) : '';
    var pend = this.derivePending[id];
    delete this.derivePending[id];
    if (pend && pend.table) this._deriveFailed[pend.table] = true;
    var msg = data && data.error ? String(data.error) : 'The derived table could not be opened.';
    this.showToast(msg, 'danger');
    this.announce(msg, { assertive: true });
  };

  // ---- cards, state and highlights driven from R (a module's proxy) -------------

  SideviewEngine.prototype.cardMetaByName = function (name) {
    var found = null;
    this.cards.forEach(function (m) { if (m.name === name) found = m; });
    return found;
  };

  function warnNoCard(name) {
    if (typeof console !== 'undefined' && console.warn) {
      console.warn('[Sideview] no card named "' + name + '"');
    }
  }

  // The port element of a column, found without building a selector from table text.
  function portOf(meta, col) {
    var ports = meta.element.querySelectorAll('.sideview-col-port');
    for (var i = 0; i < ports.length; i++) {
      if (ports[i].dataset && ports[i].dataset.colName === col) return ports[i];
    }
    return null;
  }

  /** A card sent by R: placed to the right of the others unless it brings a position. */
  SideviewEngine.prototype.addCardFromR = function (card) {
    if (!card || !card.name) return;
    // R re-sends every card on each ready: a name already on the canvas is refreshed, not doubled
    if (this.cardMetaByName(card.name)) { this.replaceCard(card); return; }
    var data = Object.assign({}, card);
    if (!data.type && data.data) data.type = 'grid';
    if (!data.id || this.cards.has(data.id)) {
      var n = this.cards.size + 1;
      while (this.cards.has('card_r' + n)) n++;
      data.id = 'card_r' + n;
    }
    var placed = data.x != null || data.y != null;
    if (!placed && data.derived && this.cards.size) {
      // a derived card goes next to its first input; freeSpotNear() settles it once it is measured
      var inMeta = this.cardMetaByName(String(asArray(data.derived.inputs)[0]));
      var inEl = inMeta && inMeta.element;
      data.x = inEl ? (parseFloat(inEl.style.left) || 0) + (inEl.offsetWidth || 340) + 24 : 40;
      data.y = inEl ? (parseFloat(inEl.style.top) || 0) : 60;
      placed = true;
      data._svDerivedPlace = true;
    } else if (!placed && this.cards.size) {
      var right = 0;
      this.cards.forEach(function (m) {
        var el = m.element;
        right = Math.max(right, (parseFloat(el.style.left) || 0) + (el.offsetWidth || 340));
      });
      data.x = right + 24;
      data.y = 60;
      placed = true;
    }
    this.addCard(data, this.cards.size);
    var meta = this.cards.get(data.id);
    if (meta && placed) delete meta.element.dataset.autoPlace;
    if (meta && data._svDerivedPlace) this.placeDerivedCard(meta);
    this.scheduleConnectorUpdate();
  };

  // Take a connection off the canvas only: the join step is disabled by the pipeline, and R
  // is not told (the work did not change, the data under it did).
  SideviewEngine.prototype.dropConnectionVisually = function (conn) {
    var i = this.connections.indexOf(conn);
    if (i < 0) return;
    if (conn.path && conn.path.parentNode) conn.path.parentNode.removeChild(conn.path);
    this.connections.splice(i, 1);
    pruneHitPaths(this);
  };

  // Undo and redo change the join steps, not the canvas: take the splines of a key the steps no longer
  // have off the canvas, and draw again the ones they have back. R is not told (as dropConnectionVisually).
  // Only a pipeline made of join steps is followed: replaced by code (AI, Copilot) it has no keys to read.
  SideviewEngine.prototype.syncSplinesToJoins = function () {
    var self = this;
    var steps = this.pipeline.steps || [];
    if (steps.some(function (s) { return s.kind === 'custom'; })) return;
    var want = {};
    steps.forEach(function (s) {
      if (s.kind !== 'join') return;
      (s.by || []).forEach(function (p) { want[JSON.stringify([s.table, s.right, p.left, p.right])] = s; });
    });
    var have = {};
    this.connections.slice().forEach(function (c) {
      var k = JSON.stringify([c.fromTable, c.toTable, c.fromCol, c.toCol]);
      if (!want[k]) self.dropConnectionVisually(c); else have[k] = true;
    });
    Object.keys(want).forEach(function (k) {
      if (have[k]) return;
      var a = JSON.parse(k);
      var from = self.findPortElement(a[0], a[2]);
      var to = self.findPortElement(a[1], a[3]);
      if (!from || !to) return;
      var fromCard = from.closest('.sideview-card'), toCard = to.closest('.sideview-card');
      self._connSeq = (self._connSeq || 0) + 1;
      var connId = 'conn_' + Date.now() + '_' + self._connSeq;
      var path = document.createElementNS('http://www.w3.org/2000/svg', 'path');
      path.setAttribute('class', 'sideview-connector-path');
      path.dataset.connId = connId;
      self.decorateAccepted(path, self.nextJoinPattern());
      var titleEl = document.createElementNS('http://www.w3.org/2000/svg', 'title');
      titleEl.textContent = 'Click to disconnect ' + a[2] + ' ↔ ' + a[3];
      path.appendChild(titleEl);
      self.svg.appendChild(path);
      attachHitPath(self, path);
      self.connections.push({
        id: connId, path: path,
        fromCard: fromCard.dataset.cardId, fromTable: a[0], fromCol: a[2], fromElement: from,
        toCard: toCard.dataset.cardId, toTable: a[1], toCol: a[3], toElement: to,
        type: want[k].type || 'left_join'
      });
    });
    this.updateConnectors();
  };

  // What a refresh or removal invalidates: join checks and column profiles are rebuilt on demand.
  SideviewEngine.prototype.resetDataCaches = function () {
    this.pipeline.clearJoinChecks();
    this.joinDiag = {};
    this.joinDiagPending = {};
    this.joinDiagQuiet = {};
    this.colProfiles = {};
    this.colProfilePending = {};
    this.ruleChecks = {};
    this.rulePending = {};
    this.joinCheckStepId = null;
    this.renderPipeline();
    this.renderJoinCheck();
    this.renderInspector();
    this.renderRules();
  };

  // What a header filter was made for: a number, text, ... (the type itself where the filters know no more).
  function filterKind(type) { return global.SideviewPipeline.colClass(type) || String(type || ''); }

  function stepsPhrase(n) { return n + ' step' + (n === 1 ? '' : 's') + ' disabled'; }

  /**
   * Rebuild a card from new data under the same name, keeping where it is and how big, and the
   * header sort / filter and highlights on columns that are still there.
   * Steps that need a column the new data lacks are disabled; splines on a dropped column go.
   * Returns { disabled, missing }, or null when no card has that name.
   */
  SideviewEngine.prototype.replaceCard = function (cardData) {
    var name = cardData && cardData.name;
    var meta = this.cardMetaByName(name);
    if (!meta) { warnNoCard(name); return null; }
    this.closeCardMenu(name);
    // a merge check on this card is out of date: it is asked again (with the plan) when the pipeline renders
    this.forgetSuppChecks(name);
    var el = meta.element;
    if (el.classList.contains('is-maximized')) {
      this.toggleMaximizeCard(el, el.querySelector('[data-action="maximize-card"]'));
    }
    var minimized = el.classList.contains('is-minimized');
    var geo = {
      x: parseFloat(el.style.left) || 0,
      y: parseFloat(el.style.top) || 0,
      width: el.style.width || '',
      height: minimized ? (el._svRestoreHeight || '') : (el.style.height || ''),
      sized: el.classList.contains('sv-sized'),
      userSized: el.dataset.svUserSized === 'true',
      auto: el.dataset.autoPlace
    };
    var oldVt = el._virtualTable;
    var view = cardViewOf(el);
    var oldType = {};
    view.filters.forEach(function (v) { if (v.col) oldType[v.col] = oldVt.filterType(v.col); });
    var oldColumns = [];
    el.querySelectorAll('.sideview-col-port').forEach(function (port) {
      if (port.dataset && port.dataset.colName !== undefined) oldColumns.push(port.dataset.colName);
    });
    var highlights = [];
    if (oldVt && oldVt.highlightedColumns) {
      oldVt.highlightedColumns.forEach(function (color, col) { highlights.push([col, color]); });
    }
    if (oldVt && oldVt.destroy) oldVt.destroy();
    if (this._cardResizeObserver) this._cardResizeObserver.unobserve(el);
    if (el.parentNode) el.parentNode.removeChild(el);
    this.syncScrollCards.delete(meta.id);

    // R rebuilds a derived card under the same name with a new id: the card takes it (rows requests and
    // CDISC updates name cards by id); a joint on the old id follows
    var newId = meta.id;
    if (cardData.id && cardData.id !== meta.id && !this.cards.has(cardData.id)) {
      newId = String(cardData.id);
      this.cards.delete(meta.id);
      if (this._hiddenGeom) delete this._hiddenGeom[meta.id];
      this.connections.forEach(function (c) {
        if (c.fromCard === meta.id) c.fromCard = newId;
        if (c.toCard === meta.id) c.toCard = newId;
      });
    }
    var data = Object.assign({}, cardData, { id: newId, x: geo.x, y: geo.y });
    if (!data.type && data.data) data.type = 'grid';
    var hadStep = meta.hadStep;
    this.addCard(data, 0);
    var next = this.cards.get(newId);
    if (hadStep) next.hadStep = true;
    var nel = next.element;
    if (geo.width) nel.style.width = geo.width;
    if (geo.height) nel.style.height = geo.height;
    if (geo.sized) nel.classList.add('sv-sized');
    if (geo.userSized) nel.dataset.svUserSized = 'true';
    if (geo.auto === undefined) delete nel.dataset.autoPlace;
    if (minimized) this.toggleMinimizeCard(nel, nel.querySelector('[data-action="minimize-card"]'));

    var columns = Object.keys(cardData.data || {});
    var nvt = nel._virtualTable;
    if (nvt) {
      highlights.forEach(function (h) { if (columns.indexOf(h[0]) >= 0) nvt.highlightedColumns.set(h[0], h[1]); });
      if (highlights.length) nvt.render();
    }

    // Splines: drop those on a column that is gone; point the rest at the new ports.
    var self = this;
    this.connections.slice().forEach(function (c) {
      var touchesFrom = c.fromTable === name, touchesTo = c.toTable === name;
      if (!touchesFrom && !touchesTo) return;
      if ((touchesFrom && columns.indexOf(c.fromCol) < 0) || (touchesTo && columns.indexOf(c.toCol) < 0)) {
        self.dropConnectionVisually(c);
        return;
      }
      if (touchesFrom) c.fromElement = portOf(next, c.fromCol) || c.fromElement;
      if (touchesTo) c.toElement = portOf(next, c.toCol) || c.toElement;
    });
    // Suggested joins follow in the same way; one on a column that is gone goes, with its whole group.
    this.suggestedConnections.forEach(function (s) {
      if (s.fromTable === name) s.fromElement = portOf(next, s.fromCol);
      if (s.toTable === name) s.toElement = portOf(next, s.toCol);
    });
    this.dropSuggestions(function (s) { return !s.fromElement || !s.toElement; });

    var out = this.pipeline.disableMissing(name, columns, oldColumns);
    // R rebuilt a derived card from the new data and recomputed its plan (a SUPP merge's IDVARs, key kinds):
    // the derive step takes it, or $code() would compose the old plan against the new rows
    if (cardData.derived && global.SideviewPipeline) {
      var dd = cardData.derived;
      var fresh = global.SideviewPipeline.deriveStep(name, dd.op, dd.inputs, dd.args);
      var dstep = this.pipeline.steps.filter(function (st) { return st.kind === 'derive' && st.table === name; })[0];
      if (dstep) this.pipeline.refit(dstep.id, { op: fresh.op, inputs: fresh.inputs, args: fresh.args, key: fresh.key });
    }
    // The header sort / filter stays on the card where its column is still there and its step was not disabled.
    var self2 = this;
    var offIds = {};
    out.disabled.forEach(function (d) { offIds[d.id] = true; });
    var stillOn = function (kind, col) {
      return !self2.pipeline.steps.some(function (st) {
        if (!offIds[st.id] || st.table !== name || st.kind !== kind) return false;
        return kind === 'arrange'
          ? (st.cols || []).some(function (c) { return c && c.col === col; })
          : (st.condCols || []).indexOf(col) >= 0;
      });
    };
    var keepSort = view.sorts.filter(function (v) { return columns.indexOf(v.col) >= 0 && stillOn('arrange', v.col); })[0];
    var keepFilter = view.filters.filter(function (v) {
      return global.SideviewPipeline.isTableOp(v.op) || (columns.indexOf(v.col) >= 0 && stillOn('filter', v.col));
    })[0];
    // a filter made for a number says nothing about text (R refuses it): it goes, with its step
    var retyped = null;
    if (keepFilter && keepFilter.col && nvt &&
        filterKind(oldType[keepFilter.col]) !== filterKind(nvt.filterType(keepFilter.col))) {
      retyped = keepFilter.col;
      keepFilter = undefined;
      // undo would bring the step back for the old data, as with a disabled one
      if (this.pipeline.removeKey(headerFilterKey(name), 'filter')) this.pipeline.clearHistory();
    }
    if (keepSort || keepFilter) this.applyCardView(nel, keepSort, keepFilter);
    this.resetDataCaches();
    var said = [];
    if (out.disabled.length) said.push(stepsPhrase(out.disabled.length) + ' (' + out.missing.join(', ') + ' not found)');
    if (retyped !== null) said.push('the filter on ' + retyped + ' is off, its type changed');
    if (said.length) this.showToast(name + ' refreshed: ' + said.join('; '), 'warning');
    this.scheduleConnectorUpdate();
    this.scheduleSnapshot();
    return out;
  };

  /** Take away the drawn suggestions `test` picks; a suggested group goes whole when one of its lines does. */
  SideviewEngine.prototype.dropSuggestions = function (test) {
    var self = this;
    var gone = {};
    this.suggestedConnections.forEach(function (s) { if (s.group && test(s)) gone[s.group] = true; });
    this.suggestedConnections = this.suggestedConnections.filter(function (s) {
      var drop = test(s) || (!!s.group && !!gone[s.group]);
      if (drop && s.dm) self._dmDropped = true;
      if (drop && s.path && s.path.parentNode) s.path.parentNode.removeChild(s.path);
      return !drop;
    });
    this.suggestionsChanged();
  };

  /** Take a card off the canvas; its steps and joins are disabled, not deleted. */
  SideviewEngine.prototype.removeCard = function (name) {
    var meta = this.cardMetaByName(name);
    if (!meta) { warnNoCard(name); return null; }
    this.closeCardMenu(name);
    this.forgetSuppChecks(name);
    var self = this;
    this.connections.slice().forEach(function (c) {
      if (c.fromTable === name || c.toTable === name) self.dropConnectionVisually(c);
    });
    this.dropSuggestions(function (s) { return s.fromTable === name || s.toTable === name; });
    var el = meta.element;
    // keyboard focus and a keyboard connect on this card move on before it goes
    if (this.access) this.access.cardRemoving(el);
    if (el.classList.contains('is-maximized')) {
      this.toggleMaximizeCard(el, el.querySelector('[data-action="maximize-card"]'));
    }
    var vt = el._virtualTable;
    if (vt && vt.destroy) vt.destroy();
    if (this._cardResizeObserver) this._cardResizeObserver.unobserve(el);
    if (el.parentNode) el.parentNode.removeChild(el);
    this.cards.delete(meta.id);
    this.syncScrollCards.delete(meta.id);
    this.syncTableMeta();

    var out = this.pipeline.disableMissing(name, null);
    this.resetDataCaches();
    if (out.disabled.length) {
      this.showToast(name + ' removed: ' + stepsPhrase(out.disabled.length), 'warning');
    }
    this.scheduleConnectorUpdate();
    this.scheduleSnapshot();
    return out;
  };

  /** Highlight a column of a table the way a header click does (one swatch colour). */
  SideviewEngine.prototype.highlightColumnIn = function (table, colIdx, colName, color) {
    if (table._virtualTable) {
      table._virtualTable.setColumnHighlight(colName, color);
      return;
    }
    var cls = color === 'clear' ? '' : 'sv-highlight-' + color;
    var cells = table.querySelectorAll('tbody tr td:nth-child(' + (colIdx + 1) + ')');
    cells.forEach(function (cell) {
      cell.className = cell.className.replace(/sv-highlight-\w+/g, '').replace('sideview-cell-highlight', '').trim();
      if (cls) cell.classList.add(cls, 'sideview-cell-highlight');
    });
  };

  /**
   * Set the highlighted columns of a card from R: those listed (and present) take the selected
   * swatch, or blue when none is selected or it is "clear"; any other column is unhighlighted.
   */
  SideviewEngine.prototype.highlightColumns = function (name, cols) {
    var meta = this.cardMetaByName(name);
    if (!meta) { warnNoCard(name); return; }
    var table = meta.element.querySelector('.sideview-table');
    if (!table) return;
    var color = (this.selectedColor && this.selectedColor !== 'clear') ? this.selectedColor : 'blue';
    var want = asArray(cols).map(String);
    var ths = table.querySelectorAll('thead th');
    for (var i = 0; i < ths.length; i++) {
      var col = ths[i].dataset.colName;
      if (col === undefined) continue;
      this.highlightColumnIn(table, ths[i].cellIndex !== undefined ? ths[i].cellIndex : i, col,
        want.indexOf(col) >= 0 ? color : 'clear');
    }
  };

  // ---- module readiness and snapshot -------------------------------------------

  // Tell R this canvas is on the page (it answers with its cards). Shiny.setInputValue appears
  // only once the session connects: retry until then.
  SideviewEngine.prototype.sendReady = function (attempt) {
    var self = this;
    if (this._destroyed) return;
    if (this.send('sideview_ready', { nonce: Date.now() })) return;
    if (attempt >= 120 || !this.container.isConnected) return;
    setTimeout(function () { self.sendReady(attempt + 1); }, 250);
  };

  // A card resized by hand (CSS resize) changes the saved view: report it, debounced.
  SideviewEngine.prototype.observeCardSize = function (cardEl) {
    if (typeof this.options.ns !== 'string' || typeof global.ResizeObserver !== 'function') return;
    var self = this;
    if (!this._cardResizeObserver) {
      this._cardResizeObserver = new global.ResizeObserver(function () { self.scheduleSnapshot(); });
    }
    this._cardResizeObserver.observe(cardEl);
  };

  var SNAPSHOT_DELAY = 300;

  /** Module only: send the pipeline, code and workspace to R once changes have settled. */
  SideviewEngine.prototype.scheduleSnapshot = function () {
    if (typeof this.options.ns !== 'string' || !this._constructed || this._destroyed) return;
    var self = this;
    if (this._snapshotTimer) clearTimeout(this._snapshotTimer);
    this._snapshotTimer = setTimeout(function () {
      self._snapshotTimer = null;
      self.sendSnapshot();
    }, SNAPSHOT_DELAY);
  };

  SideviewEngine.prototype.sendSnapshot = function () {
    if (this.container.isConnected === false) return;
    var code = this.pipeline.compose();
    var names = [];
    this.cards.forEach(function (m) { names.push(m.name); });
    this.send('sideview_snapshot', {
      code: isNoCode(code) ? '' : code,
      // the Data model view's text, from the same checks: a snapshot never asks for one
      dm_code: this.pipeline.dmCode(this.joinDiag).code,
      // the Validation rules view's text, from the counts in hand (one not in yet is no mark)
      pointblank_code: this.pipeline.pointblankCode({ joins: this.joinDiag, rules: this.ruleChecks }, this.rules).code,
      pipeline: JSON.stringify(this.pipeline.steps),
      state: JSON.stringify(this.getState()),
      cards: names
    });
  };

  /**
   * Compute cubic bezier curve path string between two ports
   */
  /**
   * Remove a single connection by ID and update code
   */
  SideviewEngine.prototype.removeConnection = function (connId) {
    var self = this;
    var index = -1;
    for (var i = 0; i < this.connections.length; i++) {
      if (this.connections[i].id === connId) {
        index = i;
        break;
      }
    }
    if (index === -1) return;

    var conn = this.connections[index];
    if (conn.path && conn.path.parentNode) {
      conn.path.parentNode.removeChild(conn.path);
    }
    this.connections.splice(index, 1);
    pruneHitPaths(this);

    this.pipeline.removeJoinKey(conn.fromTable, conn.toTable, conn.fromCol, conn.toCol);

    this.showToast('Disconnected ' + conn.fromCol + ' ↔ ' + conn.toCol, 'info');
    self.send('column_disconnected', {
      conn_id: connId,
      from_table: conn.fromTable,
      from_col: conn.fromCol,
      to_table: conn.toTable,
      to_col: conn.toCol,
      remaining_count: this.connections.length,
      code: this.generatedCode || ''
    });
  };

  SideviewEngine.prototype.getBezierPath = function (p1, p2) {
    var dir = p2.x >= p1.x ? 1 : -1;
    var dx = Math.max(40, Math.abs(p2.x - p1.x) * 0.45) * dir;
    return 'M ' + p1.x + ' ' + p1.y + ' C ' + (p1.x + dx) + ' ' + p1.y + ', ' +
      (p2.x - dx) + ' ' + p2.y + ', ' + p2.x + ' ' + p2.y;
  };

  /**
   * Redraw all SVG connector splines based on current port coordinates in viewport space
   */
  /**
   * Screen rect a spline should attach to for a port. Falls back to the card
   * header when the card is minimized, and clamps to the visible body when the
   * column is scrolled out of view horizontally.
   */
  SideviewEngine.prototype.portAnchorRect = function (portEl) {
    var r = portEl.getBoundingClientRect();
    var card = portEl.closest ? portEl.closest('.sideview-card') : null;
    if (!card) return r;
    var header = card.querySelector('.sideview-card-header');
    if (card.classList.contains('is-minimized') || (r.width === 0 && r.height === 0)) {
      return header ? header.getBoundingClientRect() : card.getBoundingClientRect();
    }
    var body = card.querySelector('.sideview-card-body');
    if (body) {
      var b = body.getBoundingClientRect();
      if (b.width > 0) {
        var cx = Math.min(Math.max(r.left + r.width / 2, b.left), b.right);
        var cy = Math.min(Math.max(r.top + r.height / 2, b.top), b.bottom);
        return { left: cx - r.width / 2, top: cy - r.height / 2, width: r.width, height: r.height };
      }
    }
    return r;
  };

  SideviewEngine.prototype.updateConnectors = function () {
    var self = this;
    var viewportRect = this.viewport.getBoundingClientRect();
    var scale = this.panzoom ? this.panzoom.getScale() : 1;

    var allConns = (this.connections || []).concat(this.suggestedConnections || []);
    allConns.forEach(function (conn) {
      if (!conn.fromElement || !conn.toElement || !conn.path) return;

      var r1 = self.portAnchorRect(conn.fromElement);
      var r2 = self.portAnchorRect(conn.toElement);

      var p1 = {
        x: (r1.left + r1.width / 2 - viewportRect.left) / scale,
        y: (r1.top + r1.height / 2 - viewportRect.top) / scale
      };

      var p2 = {
        x: (r2.left + r2.width / 2 - viewportRect.left) / scale,
        y: (r2.top + r2.height / 2 - viewportRect.top) / scale
      };

      var d = self.getBezierPath(p1, p2);
      conn.path.setAttribute('d', d);
      if (conn.path._svHit) conn.path._svHit.setAttribute('d', d);
    });
    pruneHitPaths(this);
  };

  // Legacy entry points: both now act on the pipeline (and are undoable).
  SideviewEngine.prototype.resetDrawerCode = function () {
    this.pipeline.clear();
  };

  SideviewEngine.prototype.updateDrawerCode = function (code, label) {
    if (isNoCode(code)) return this.resetDrawerCode();
    this.pipeline.replaceWithCode(String(code).trim(), label);
  };

  /**
   * Display a status toast banner
   */
  /**
   * Check if auto-clear checkbox is checked
   */
  SideviewEngine.prototype.shouldAutoClear = function () {
    var toggle = this.container.querySelector('.sideview-autoclear-toggle');
    return toggle ? toggle.checked : false;
  };

  /**
   * Clear all active operations, connector curves, port selections, and generated code
   */
  SideviewEngine.prototype.clearOperations = function (silent) {
    var self = this;

    // 0. Remove suggested splines and reset suggested connections
    this.clearSuggestedSplines();
    if (this.cleanupDraft) this.cleanupDraft();

    // 1. Remove all SVG connector paths from the DOM
    if (this.connections && this.connections.length > 0) {
      this.connections.forEach(function (conn) {
        if (conn.path && conn.path.parentNode) {
          conn.path.parentNode.removeChild(conn.path);
        }
      });
    }
    this.connections = [];

    if (this.svg) {
      var extraPaths = this.svg.querySelectorAll('.sideview-connector-path');
      extraPaths.forEach(function (p) { p.remove(); });
    }
    pruneHitPaths(this);

    // 2. Clear port selections
    if (this.activePort) {
      if (this.activePort.element) {
        this.activePort.element.classList.remove('connecting', 'active', 'selected');
      }
      this.activePort = null;
    }
    if (this.selectedPort) {
      this.selectedPort.classList.remove('active', 'selected', 'connecting');
      this.selectedPort = null;
    }
    var activePorts = this.container.querySelectorAll('.sideview-col-port.active, .sideview-col-port.selected, .sideview-col-port.connecting');
    activePorts.forEach(function (p) { p.classList.remove('active', 'selected', 'connecting'); });

    // Reset all VirtualTable instances
    this.cards.forEach(function (card) {
      var vt = card.virtualTable || (card.element ? card.element._virtualTable : null);
      if (vt) {
        vt.clearFilter();
        vt.sort(-1, null, 'none');
        vt.clearHighlights();
      }
    });

    // 2b. Reset all column sort indicators and row filters
    this.closeActivePopover();
    this.container.querySelectorAll('.sideview-row-filtered').forEach(function (r) {
      r.classList.remove('sideview-row-filtered');
    });
    this.container.querySelectorAll('.sideview-sort-btn').forEach(function (b) {
      setIcon(b, 'sort');
      b.classList.remove('active');
    });
    this.container.querySelectorAll('.sideview-filter-btn').forEach(function (b) {
      b.classList.remove('active');
    });
    this.container.querySelectorAll('thead th').forEach(function (th) {
      th.dataset.sortState = 'none';
    });

    // 3. Clear discrepancy highlighting
    var discCells = this.container.querySelectorAll('.sideview-discrepancy-fuzzy, .sideview-discrepancy-diff');
    discCells.forEach(function (c) {
      c.classList.remove('sideview-discrepancy-fuzzy', 'sideview-discrepancy-diff');
    });

    // 4. Reset generated code and drawer UI
    this.resetDrawerCode();
    this.listHook('refresh');

    // 5. Notify user if not silent
    if (!silent) {
      this.showToast('Tidyverse operations and connectors cleared.', 'info');
    }
    self.send('clear_operations', { timestamp: Date.now() });
  };

  // ---- drawer: tabs, pipeline view, builders --------------------------------
  // The tab strip and pane containers are owned here so the server-rendered
  // gadget markup and the widget markup cannot drift apart.
  var DRAWER_TABS = [
    { id: 'pipeline', label: 'Pipeline' },
    { id: 'filter', label: 'Filter' },
    { id: 'arrange', label: 'Arrange' },
    { id: 'mutate', label: 'Mutate' },
    { id: 'recode', label: 'Recode' },
    { id: 'summarise', label: 'Summarise' },
    { id: 'inspect', label: 'Inspect' },
    { id: 'discrepancy', label: 'Discrepancy' },
    { id: 'chat', label: 'Copilot' }
  ];
  var BUILDER_TABS = { filter: 1, arrange: 1, mutate: 1, recode: 1, summarise: 1, stack: 1, compare: 1 };
  // Stack and Compare are R's checks: their tabs exist only when an R session backs the engine
  function drawerTabsFor(engine) {
    if (!engine.hasR()) return DRAWER_TABS;
    var out = DRAWER_TABS.slice();
    out.splice(6, 0, { id: 'stack', label: 'Stack' }, { id: 'compare', label: 'Compare' });
    return out;
  }
  var TAB_ALIASES = { join: 'pipeline', copilot: 'chat' };

  function arrangeKey(table) { return JSON.stringify(['arrange', table]); }
  function headerFilterKey(table) { return JSON.stringify(['header-filter', table]); }

  SideviewEngine.prototype.ensureDrawer = function () {
    var drawer = this.container.querySelector('.sideview-drawer');
    if (!drawer) return;
    var tabs = drawer.querySelector('.sideview-drawer-tabs');
    if (tabs) {
      tabs.setAttribute('role', 'tablist');
      tabs.innerHTML = drawerTabsFor(this).map(function (t, i) {
        return '<button type="button" class="sideview-drawer-tab' + (i === 0 ? ' active' : '') +
          '" data-tab="' + t.id + '" role="tab" aria-selected="' + (i === 0) + '">' + t.label + '</button>';
      }).join('');
    }
    var content = drawer.querySelector('.sideview-drawer-content');
    if (!content) return;
    drawerTabsFor(this).forEach(function (t) {
      if (content.querySelector('[data-pane="' + t.id + '"]')) return;
      var pane = document.createElement('div');
      pane.className = 'sideview-tab-pane sideview-' + t.id + '-pane' + (BUILDER_TABS[t.id] ? ' sideview-builder-pane' : '');
      pane.dataset.pane = t.id;
      pane.style.display = 'none';
      content.appendChild(pane);
    });
    var pp = content.querySelector('[data-pane="pipeline"]');
    if (pp && !pp.querySelector('.sideview-step-list')) {
      var desc = pp.querySelector('.sideview-drawer-desc');
      if (desc) desc.remove();
      var bar = document.createElement('div');
      bar.className = 'sideview-pipeline-bar';
      bar.innerHTML = [
        '<button type="button" class="sideview-icon-btn" data-action="pipeline-undo" title="Undo (Ctrl+Z)" aria-label="Undo">' + icon('undo') + '</button>',
        '<button type="button" class="sideview-icon-btn" data-action="pipeline-redo" title="Redo (Ctrl+Y)" aria-label="Redo">' + icon('redo') + '</button>',
        '<label class="sideview-pipe-choice">Pipe <select class="sideview-pipe-select" aria-label="Pipe operator">',
        '<option value="%&gt;%">%&gt;%</option><option value="|&gt;">|&gt;</option></select></label>',
        '<label class="sideview-code-choice">Code <select class="sideview-code-select" aria-label="Code style">',
        '<option value="dplyr">dplyr</option><option value="pharmaverse">pharmaverse</option></select></label>',
        '<button type="button" class="sideview-btn sideview-dm-toggle" data-action="show-data-model" aria-expanded="false">' +
        'Data model (dm package)</button>',
        '<button type="button" class="sideview-btn sideview-pb-toggle" data-action="show-pointblank" aria-expanded="false">' +
        'Validation rules (pointblank)</button>',
        '<button type="button" class="sideview-btn sideview-spec-toggle" data-action="show-spec-check" aria-expanded="false"' +
        (this.specToggleShown() ? '' : ' hidden') + '>Spec check (metacore)</button>',
        '<span class="sideview-step-count" aria-live="polite"></span>'
      ].join('');
      var list = document.createElement('ol');
      list.className = 'sideview-step-list';
      list.setAttribute('aria-label', 'Pipeline steps');
      pp.insertBefore(list, pp.firstChild);
      pp.insertBefore(bar, list);
      var dmPanel = document.createElement('div');
      dmPanel.className = 'sideview-dm-panel';
      dmPanel.hidden = true;
      pp.insertBefore(dmPanel, list);
      var pbPanel = document.createElement('div');
      pbPanel.className = 'sideview-pb-panel';
      pbPanel.hidden = true;
      pp.insertBefore(pbPanel, list);
      var specPanel = document.createElement('div');
      specPanel.className = 'sv-spec-panel';
      specPanel.hidden = true;
      pp.insertBefore(specPanel, list);
    }
  };

  SideviewEngine.prototype.activateDrawerTab = function (tabName) {
    tabName = TAB_ALIASES[tabName] || tabName;
    this.activeDrawerTab = tabName;
    this.container.querySelectorAll('.sideview-drawer-tab').forEach(function (t) {
      var on = t.dataset.tab === tabName;
      t.classList.toggle('active', on);
      t.setAttribute('aria-selected', on ? 'true' : 'false');
    });
    this.container.querySelectorAll('.sideview-drawer-content > .sideview-tab-pane').forEach(function (p) {
      var on = p.dataset.pane === tabName;
      p.style.display = on ? (tabName === 'chat' ? 'flex' : '') : 'none';
    });
    if (BUILDER_TABS[tabName]) this.renderBuilder(tabName);
    if (tabName === 'inspect') this.renderInspector();
  };

  SideviewEngine.prototype.recordSort = function (table, col, direction) {
    if (direction === 'none') {
      this.pipeline.removeKey(arrangeKey(table), 'arrange');
    } else {
      this.pipeline.add({
        kind: 'arrange', key: arrangeKey(table), table: table,
        cols: [{ col: col, desc: direction === 'desc' }], source: 'header'
      }, 'arrange');
    }
    return this.generatedCode;
  };

  SideviewEngine.prototype.undoPipeline = function () {
    if (this.pipeline.undo()) this.showToast('Undid last pipeline change', 'info', null, { silent: true });
  };

  SideviewEngine.prototype.redoPipeline = function () {
    if (this.pipeline.redo()) this.showToast('Redid pipeline change', 'info', null, { silent: true });
  };

  // ---- the date-rule row and Strict on a join step ----------------------------------

  var RULE_SHAPE_CHOICES = [
    ['none', 'No rule'], ['between', 'Between'], ['window', 'Window'],
    ['before', 'Nearest before'], ['after', 'Nearest after'], ['overlaps', 'Overlaps']
  ];
  var RULE_PICK_KINDS = { 'Date': 1, 'date-time': 1, 'numeric': 1 };
  var STRICT_TITLE = 'Add relationship and unmatched checks from the join check';
  var NEAREST_TOAST = 'Nearest-match rules need a left, inner, semi or anti join: switched to left join.';

  function isNearestShape(shape) { return shape === 'before' || shape === 'after'; }

  /** A table's column-to-kind map as the pipeline holds it ({} for an unknown table). */
  SideviewEngine.prototype.tableKinds = function (name) {
    var t = this.pipeline.tables[name];
    return (t && t.kinds) || {};
  };

  /** The join-type select, the rule button and the Strict checkbox of a join step. */
  SideviewEngine.prototype.joinOptionsHtml = function (s) {
    var P = global.SideviewPipeline;
    var p = this.pipeline;
    var nearest = !!s.rule && isNearestShape(s.rule.shape);
    var sel = '<select class="sideview-step-jointype" aria-label="Join type">' +
      P.JOIN_TYPES.map(function (j) {
        var off = nearest && (j === 'right_join' || j === 'full_join');
        return '<option value="' + j + '"' + (j === s.type ? ' selected' : '') + (off ? ' disabled' : '') + '>' +
          j.replace('_join', '') + '</option>';
      }).join('') + '</select>';
    var open = !!this.ruleDraft && this.ruleDraft.stepId === s.id;
    var bad = !!s.rule && !!p.joinRuleProblem(s);
    var btn = '<button type="button" class="sideview-step-rule' + (s.rule ? ' has-rule' : '') + (open ? ' is-open' : '') +
      (bad ? ' is-invalid' : '') + '" data-step-action="rule" aria-label="Date rule" title="Date rule" aria-expanded="' +
      (open ? 'true' : 'false') + '">' + icon('calendar') +
      (bad ? '<span class="sideview-step-rule-label is-invalid">Rule needs fixing</span>' : '') + '</button>';
    // Columns: which right-table columns the join brings in (a semi or anti join brings none)
    var colsBtn = '';
    if (s.type !== 'semi_join' && s.type !== 'anti_join') {
      var tr = p.tables[s.right];
      var known = tr && tr.columns ? p.columnsBefore(s.right, tr.columns) : null;
      var copen = this.colsOpen === s.id;
      colsBtn = '<button type="button" class="sideview-step-cols' + (Array.isArray(s.cols) ? ' has-cols' : '') +
        (copen ? ' is-open' : '') + '" data-step-action="cols" aria-label="Columns from ' + escapeHtml(s.right) +
        '" aria-expanded="' + (copen ? 'true' : 'false') + '"' +
        (known ? '' : ' disabled title="' + escapeHtml(s.right + ' has steps that change its columns') + '"') +
        '>Columns</button>';
    }
    // Strict is greyed (and keeps its flag) where the join check's arguments would not hold
    var applies = p.strictApplies(s);
    var strict = '<label class="sideview-step-strict-label"><input type="checkbox" class="sideview-step-strict"' +
      (s.strict ? ' checked' : '') +
      (applies.ok ? ' title="' + STRICT_TITLE + '"' : ' disabled title="' + escapeHtml(applies.reason) + '"') +
      ' aria-label="Strict" /> Strict</label>';
    return '<div class="sideview-step-joinopts">' + sel + btn + colsBtn + strict + '</div>';
  };

  /**
   * The Columns picker: a heading with the count, All / None, and one box per column the join may
   * bring in. o = {right, table, columns, ticked: string[] | null, locked, already, idPrefix}: `columns`
   * are the right table's non-key columns, `ticked` the chosen ones (null: all), `locked` the rule's
   * columns (always ticked, never changeable), `already` the ones `table` has. `o.attrs` is an optional,
   * already escaped attribute string for the root (data-step-id, data-form). Every table-derived text is
   * escaped; the box carries its column in data-col.
   */
  SideviewEngine.prototype.colsPickerHtml = function (o) {
    var cols = asArray(o.columns), locked = asArray(o.locked), already = asArray(o.already);
    var ticked = Array.isArray(o.ticked) ? o.ticked : null;
    var on = function (c) { return ticked === null || ticked.indexOf(c) >= 0 || locked.indexOf(c) >= 0; };
    var k = cols.filter(on).length;
    var hid = String(o.idPrefix || 'sideview-cols') + '-heading';
    var html = '<div class="sideview-cols-row" role="group" aria-labelledby="' + escapeHtml(hid) + '"' +
      (o.attrs ? ' ' + o.attrs : '') + '>' +
      '<span class="sideview-cols-heading" id="' + escapeHtml(hid) + '">' +
      escapeHtml('Columns from ' + o.right + ' (' + k + ' of ' + cols.length + ')') + '</span>' +
      '<button type="button" class="sideview-cols-btn" data-cols-action="all" ' +
      'title="Every column, including ones a later data cut adds">All</button>' +
      '<button type="button" class="sideview-cols-btn" data-cols-action="none">None</button>' +
      '<span class="sideview-cols-break"></span>';
    cols.forEach(function (c) {
      var lock = locked.indexOf(c) >= 0;
      html += '<label class="sideview-cols-item"><input type="checkbox" class="sideview-cols-box" data-col="' +
        escapeHtml(c) + '"' + (on(c) ? ' checked' : '') + (lock ? ' disabled' : '') + ' />' +
        '<span class="sideview-cols-name">' + escapeHtml(c) + '</span>' +
        (lock ? '<span class="sideview-cols-note"> (used by the date rule)</span>' : '') +
        (already.indexOf(c) >= 0 ? '<span class="sideview-cols-note"> (already in ' + escapeHtml(o.table) + ')</span>' : '') +
        '</label>';
    });
    return html + '</div>';
  };

  /** The right table's non-key columns for a join step, from its card and steps (null: not known). */
  SideviewEngine.prototype.colsFacts = function (s) {
    var P = global.SideviewPipeline, p = this.pipeline;
    var tr = p.tables[s.right];
    var known = tr && tr.columns ? p.columnsBefore(s.right, tr.columns) : null;
    if (!known) return null;
    var keys = (s.by || []).map(function (b) { return b.right; });
    var locked = [];
    if (s.rule) {
      P.ruleSlots(s.rule.shape).forEach(function (sl) {
        var c = s.rule[sl.slot];
        if (sl.side === 'y' && typeof c === 'string' && c && locked.indexOf(c) < 0) locked.push(c);
      });
    }
    var columns = known.filter(function (c) { return keys.indexOf(c) < 0; });
    var before = p.knownColumnsBefore(s) || [];
    return {
      columns: columns,
      locked: locked.filter(function (c) { return columns.indexOf(c) >= 0; }),
      ticked: p.effectiveCols(s),
      already: columns.filter(function (c) { return before.indexOf(c) >= 0; })
    };
  };

  /** The open Columns picker of a join step ('' when it is closed or the columns are not known). */
  SideviewEngine.prototype.colsRowHtml = function (s) {
    if (this.colsOpen !== s.id) return '';
    var f = this.colsFacts(s);
    if (!f) return '';
    return this.colsPickerHtml({
      right: s.right, table: s.table, columns: f.columns, ticked: f.ticked, locked: f.locked,
      already: f.already, idPrefix: 'sideview-cols-' + s.id, attrs: 'data-step-id="' + escapeHtml(s.id) + '"'
    });
  };

  /** Open the Columns picker of a join step, or close it when it is open (the rule row closes). */
  SideviewEngine.prototype.toggleColsRow = function (id) {
    var step = this.pipeline.find(id);
    if (!step || step.kind !== 'join') return;
    if (this.colsOpen === id) {
      this.colsOpen = null;
      this.renderPipeline();
      this.focusRuleControl(id, '.sideview-step-cols');
      return;
    }
    this.colsOpen = id;
    this.ruleDraft = null;
    this.renderPipeline();
    this.focusColsOpen(id);
  };

  /** Focus the first box a person can change (a rule's column is locked), else the All button. */
  SideviewEngine.prototype.focusColsOpen = function (id) {
    var root = this.colsRoot(id);
    if (!root) return;
    var boxes = root.querySelectorAll('.sideview-cols-box');
    for (var i = 0; i < boxes.length; i++) {
      if (!boxes[i].disabled && !boxes[i].hasAttribute('disabled') && boxes[i].focus) { boxes[i].focus(); return; }
    }
    this.focusColsBtn(id, 'all');
  };

  /** Tick or untick one column (one undo step), then put the focus back on its box. */
  SideviewEngine.prototype.setColsBox = function (id, col, on) {
    var s = this.pipeline.find(id), f = s ? this.colsFacts(s) : null;
    if (!f) return;
    var now = f.ticked === null ? f.columns.slice() : f.ticked.slice();
    var at = now.indexOf(col);
    if (on && at < 0) now.push(col); else if (!on && at >= 0) now.splice(at, 1);
    this.pipeline.setJoinCols(id, now);
    this.focusColsBox(id, col);
  };

  /** All (every column, now and on later data cuts) or None (only the rule's columns). */
  SideviewEngine.prototype.setColsAll = function (id, all) {
    var s = this.pipeline.find(id);
    if (!s || s.kind !== 'join') return;
    this.pipeline.setJoinCols(id, all ? null : []);
    this.focusColsBtn(id, all ? 'all' : 'none');
  };

  SideviewEngine.prototype.colsRoot = function (id) {
    var li = this.container.querySelector('.sideview-step[data-step-id="' + cssEscape(id) + '"]');
    return li && li.querySelector('.sideview-cols-row');
  };

  SideviewEngine.prototype.focusColsBox = function (id, col) {
    var root = this.colsRoot(id);
    var boxes = root ? root.querySelectorAll('.sideview-cols-box') : [];
    for (var i = 0; i < boxes.length; i++) {
      if (boxes[i].dataset.col === col && boxes[i].focus) { boxes[i].focus(); return; }
    }
  };

  SideviewEngine.prototype.focusColsBtn = function (id, which) {
    var root = this.colsRoot(id);
    var btns = root ? root.querySelectorAll('.sideview-cols-btn') : [];
    for (var i = 0; i < btns.length; i++) {
      if (btns[i].dataset.colsAction === which && btns[i].focus) { btns[i].focus(); return; }
    }
  };

  /** The columns a rule slot may pick: date, date-time or number, and the same kind as the left pick. */
  SideviewEngine.prototype.ruleColumnChoices = function (step, rule, slot) {
    var P = global.SideviewPipeline;
    var slots = P.ruleSlots(rule.shape);
    var mine = slots.filter(function (sl) { return sl.slot === slot; })[0];
    if (!mine) return [];
    var kinds = this.tableKinds(mine.side === 'x' ? step.table : step.right);
    var want = null;
    if (mine.side === 'y') {
      var kx = this.tableKinds(step.table);
      slots.forEach(function (sl) {
        if (!want && sl.side === 'x' && rule[sl.slot] && kx[rule[sl.slot]]) want = kx[rule[sl.slot]];
      });
    }
    var out = Object.keys(kinds).filter(function (c) {
      return RULE_PICK_KINDS[kinds[c]] && (!want || kinds[c] === want);
    });
    // a pick that no longer qualifies stays visible, so the message can say why
    if (rule[slot] && out.indexOf(rule[slot]) < 0) out.unshift(rule[slot]);
    return out;
  };

  /** Keep a rule's slots to columns that exist and, on the right, to the left pick's kind. */
  SideviewEngine.prototype.pruneRule = function (step, rule) {
    var self = this;
    var slots = global.SideviewPipeline.ruleSlots(rule.shape);
    var kx = this.tableKinds(step.table), ky = this.tableKinds(step.right);
    var want = null;
    slots.forEach(function (sl) {
      if (!want && sl.side === 'x' && rule[sl.slot] && kx[rule[sl.slot]]) want = kx[rule[sl.slot]];
    });
    slots.forEach(function (sl) {
      if (sl.side !== 'y' || !rule[sl.slot]) return;
      var k = ky[rule[sl.slot]];
      if (!k || (want && k !== want)) rule[sl.slot] = '';
    });
    return rule;
  };

  /** The draft rule for another shape: compatible picks stay, window and inclusive keep their values. */
  SideviewEngine.prototype.ruleForShape = function (step, old, shape) {
    var out = { shape: shape };
    if (shape === 'none') return out;
    global.SideviewPipeline.ruleSlots(shape).forEach(function (sl) {
      out[sl.slot] = typeof old[sl.slot] === 'string' ? old[sl.slot] : '';
    });
    if (shape === 'window') {
      out.from = old.from !== undefined && old.from !== null ? old.from : -7;
      out.to = old.to !== undefined && old.to !== null ? old.to : 7;
    }
    if (isNearestShape(shape)) out.inclusive = old.inclusive !== false;
    return this.pruneRule(step, out);
  };

  var RULE_SLOT_WORDS = {
    xCol: 'date', yCol: 'date', xFrom: 'start', xTo: 'end', yFrom: 'start', yTo: 'end'
  };

  /** The open rule row of a join step ('' when it is closed). Values are filled in by syncRuleRows(). */
  SideviewEngine.prototype.ruleRowHtml = function (s) {
    var d = this.ruleDraft;
    if (!d || d.stepId !== s.id) return '';
    var P = global.SideviewPipeline;
    var self = this;
    var rule = d.rule;
    var html = '<div class="sideview-rule-row" role="group" aria-label="Date rule">' +
      '<label class="sideview-rule-field"><span class="sideview-rule-name">Rule</span>' +
      '<select class="sideview-rule-shape" aria-label="Rule shape">' +
      RULE_SHAPE_CHOICES.map(function (c) {
        return '<option value="' + c[0] + '">' + c[1] + '</option>';
      }).join('') + '</select></label>';
    P.ruleSlots(rule.shape).forEach(function (sl) {
      var tname = sl.side === 'x' ? s.table : s.right;
      var word = RULE_SLOT_WORDS[sl.slot];
      html += '<label class="sideview-rule-field"><span class="sideview-rule-name" title="' + escapeHtml(tname) + '">' +
        escapeHtml(tname) + ' ' + word + '</span>' +
        '<select class="sideview-rule-col" data-slot="' + sl.slot + '" aria-label="' + escapeHtml(tname + ' ' + word) + '">' +
        '<option value="">Pick a column</option>' +
        self.ruleColumnChoices(s, rule, sl.slot).map(function (c) {
          return '<option value="' + escapeHtml(c) + '">' + escapeHtml(c) + '</option>';
        }).join('') + '</select></label>';
    });
    if (rule.shape === 'window') {
      html += '<label class="sideview-rule-field"><span class="sideview-rule-name">From</span>' +
        '<input type="number" class="sideview-rule-from" step="1" min="-3650" max="3650" aria-label="Window start" /></label>' +
        '<label class="sideview-rule-field"><span class="sideview-rule-name">To</span>' +
        '<input type="number" class="sideview-rule-to" step="1" min="-3650" max="3650" aria-label="Window end" /></label>';
    }
    if (isNearestShape(rule.shape)) {
      html += '<label class="sideview-rule-check"><input type="checkbox" class="sideview-rule-inclusive" /> ' +
        '<span>same day counts</span></label>';
    }
    html += '<span class="sideview-rule-msg" role="alert"></span>' +
      '<span class="sideview-rule-actions"><button type="button" class="sideview-rule-apply">Apply</button>' +
      '<button type="button" class="sideview-rule-cancel">Cancel</button></span></div>';
    return html;
  };

  /** Put the draft's values into the open row's controls (properties, not attributes), then its message. */
  SideviewEngine.prototype.syncRuleRows = function () {
    var d = this.ruleDraft;
    if (!d) return;
    var li = this.container.querySelector('.sideview-step[data-step-id="' + cssEscape(d.stepId) + '"]');
    var row = li && li.querySelector('.sideview-rule-row');
    if (!row) return;
    var rule = d.rule;
    row.querySelector('.sideview-rule-shape').value = rule.shape;
    var cols = row.querySelectorAll('.sideview-rule-col');
    for (var i = 0; i < cols.length; i++) cols[i].value = rule[cols[i].dataset.slot] || '';
    var from = row.querySelector('.sideview-rule-from'), to = row.querySelector('.sideview-rule-to');
    if (from) from.value = rule.from === undefined || rule.from === null ? '' : String(rule.from);
    if (to) to.value = rule.to === undefined || rule.to === null ? '' : String(rule.to);
    var inc = row.querySelector('.sideview-rule-inclusive');
    if (inc) inc.checked = rule.inclusive !== false;
    this.updateRuleRow(li);
  };

  /** The first problem with the draft rule as it would be applied; null when fine or "none". */
  SideviewEngine.prototype.ruleDraftProblem = function (step) {
    var d = this.ruleDraft;
    if (!d || d.rule.shape === 'none') return null;
    // Apply turns a right or full join into a left join for a nearest match, so that is not a problem here
    var type = isNearestShape(d.rule.shape) ? 'left_join' : (step.type || 'left_join');
    return global.SideviewPipeline.ruleProblem(d.rule, this.tableKinds(step.table), this.tableKinds(step.right), type);
  };

  /** Refresh the message and Apply button of the open row without redrawing it. */
  SideviewEngine.prototype.updateRuleRow = function (li) {
    var d = this.ruleDraft;
    var row = li && li.querySelector ? li.querySelector('.sideview-rule-row') : null;
    var step = d ? this.pipeline.find(d.stepId) : null;
    if (!row || !step) return;
    var problem = this.ruleDraftProblem(step);
    var msg = row.querySelector('.sideview-rule-msg');
    if (msg) msg.textContent = problem || '';
    var apply = row.querySelector('.sideview-rule-apply');
    if (apply) {
      apply.disabled = !!problem;
      if (problem) apply.setAttribute('aria-disabled', 'true'); else apply.removeAttribute('aria-disabled');
    }
  };

  SideviewEngine.prototype.focusRuleControl = function (stepId, selector) {
    var li = this.container.querySelector('.sideview-step[data-step-id="' + cssEscape(stepId) + '"]');
    var el = li && li.querySelector(selector);
    if (el && el.focus) el.focus();
  };

  /** Open the rule row of a join step on its current rule, or close it when it is already open. */
  SideviewEngine.prototype.toggleRuleRow = function (id) {
    var step = this.pipeline.find(id);
    if (!step || step.kind !== 'join') return;
    if (this.ruleDraft && this.ruleDraft.stepId === id) { this.closeRuleRow(); return; }
    var rule = step.rule ? JSON.parse(JSON.stringify(step.rule)) : { shape: 'none' };
    this.colsOpen = null;
    this.ruleDraft = { stepId: id, rule: rule };
    this.renderPipeline();
    this.focusRuleControl(id, '.sideview-rule-shape');
  };

  SideviewEngine.prototype.closeRuleRow = function () {
    var d = this.ruleDraft;
    if (!d) return false;
    this.ruleDraft = null;
    this.renderPipeline();
    this.focusRuleControl(d.stepId, '.sideview-step-rule');
    return true;
  };

  /** Apply the draft: "none" clears the rule; a nearest match on a right or full join becomes a left join. */
  SideviewEngine.prototype.applyRule = function () {
    var d = this.ruleDraft;
    if (!d) return;
    var step = this.pipeline.find(d.stepId);
    if (!step) { this.ruleDraft = null; this.renderPipeline(); return; }
    if (this.ruleDraftProblem(step)) return;
    var rule = d.rule.shape === 'none' ? null : JSON.parse(JSON.stringify(d.rule));
    var switched = !!rule && isNearestShape(rule.shape) && (step.type === 'right_join' || step.type === 'full_join');
    var id = d.stepId;
    this.ruleDraft = null;
    if (!this.pipeline.setJoinRule(id, rule)) this.renderPipeline();
    if (switched) this.showToast(NEAREST_TOAST, 'info');
    this.focusRuleControl(id, '.sideview-step-rule');
  };

  /** A change in one of the open row's controls: update the draft, redraw when the choices change. */
  SideviewEngine.prototype.onRuleControl = function (t) {
    var d = this.ruleDraft;
    if (!d || !t || !t.classList) return false;
    var li = t.closest ? t.closest('[data-step-id]') : null;
    if (!li || li.dataset.stepId !== d.stepId) return false;
    var step = this.pipeline.find(d.stepId);
    if (!step) return false;
    if (t.classList.contains('sideview-rule-shape')) {
      d.rule = this.ruleForShape(step, d.rule, t.value);
      this.renderPipeline();
      this.focusRuleControl(d.stepId, '.sideview-rule-shape');
    } else if (t.classList.contains('sideview-rule-col')) {
      var slot = t.dataset.slot;
      d.rule[slot] = t.value;
      this.pruneRule(step, d.rule);
      this.renderPipeline();
      this.focusRuleControl(d.stepId, '.sideview-rule-col[data-slot="' + slot + '"]');
    } else if (t.classList.contains('sideview-rule-from')) {
      d.rule.from = t.value;
      this.updateRuleRow(li);
    } else if (t.classList.contains('sideview-rule-to')) {
      d.rule.to = t.value;
      this.updateRuleRow(li);
    } else if (t.classList.contains('sideview-rule-inclusive')) {
      d.rule.inclusive = !!t.checked;
      this.updateRuleRow(li);
    } else {
      return false;
    }
    return true;
  };

  /** The first input of a derive step that is neither on the canvas nor written by a live derive step. */
  SideviewEngine.prototype.deriveWaiting = function (s) {
    var p = this.pipeline;
    var miss = asArray(s.inputs).filter(function (n) {
      return !p.tables[n] && !p.steps.some(function (x) { return x !== s && x.kind === 'derive' && x.table === n && p.deriveLive(x); });
    })[0];
    return miss === undefined ? 'its inputs' : String(miss);
  };

  SideviewEngine.prototype.renderPipeline = function () {
    var self = this;
    var P = global.SideviewPipeline;
    var p = this.pipeline;
    var code = p.compose();
    this.generatedCode = code;
    if (this.listView) this.listView.renderSummary();
    var codeText = this.container.querySelector('.sideview-code-text');
    if (codeText) codeText.textContent = code || CODE_PLACEHOLDER;

    // an open rule row belongs to a step that still exists
    if (this.ruleDraft && !p.find(this.ruleDraft.stepId)) this.ruleDraft = null;
    // an open Columns picker belongs to a join step that still brings columns
    if (this.colsOpen) {
      var cstep = p.find(this.colsOpen);
      if (!cstep || cstep.kind !== 'join' || cstep.type === 'semi_join' || cstep.type === 'anti_join') this.colsOpen = null;
    }
    var n = p.steps.length;
    this.noteNewJoins();
    var list = this.container.querySelector('.sideview-step-list');
    if (list) {
      if (!n) {
        list.innerHTML = '<li class="sideview-step-empty">No steps yet. Connect two columns, ' +
          'sort or filter from a header, or add a step from the builder tabs.</li>';
      } else {
        list.innerHTML = p.steps.map(function (s, i) {
          var on = s.enabled !== false;
          var label = p.describe(s);
          var title = s.kind === 'custom' ? String(s.code || '').split('\n')[0] : label;
          var join = '';
          var ruleRow = '';
          var colsRow = '';
          var diag = '';
          if (s.kind === 'derive') {
            // a derived table: no enable toggle (the card is there or it is not); not live: what it waits for
            var waiting = p.deriveLive(s) ? '' : self.deriveWaiting(s);
            var dtext = 'Derived: ' + s.table + ' from ' + asArray(s.inputs).join(' and ') +
              (waiting ? ' (waiting for ' + waiting + ')' : '');
            return '<li class="sideview-step is-derive' + (waiting ? ' is-waiting is-disabled' : '') +
              '" data-step-id="' + escapeHtml(s.id) + '" id="' + escapeHtml(self.stepElId(s)) + '" tabindex="-1">' +
              '<span class="sideview-step-text" title="' + escapeHtml(dtext) + '">' + escapeHtml(dtext) + '</span>' +
              '<button type="button" class="sideview-icon-btn" data-step-action="up" aria-label="Move step up"' +
              (i === 0 ? ' disabled' : '') + '>' + icon('chevronUp') + '</button>' +
              '<button type="button" class="sideview-icon-btn" data-step-action="down" aria-label="Move step down"' +
              (i === n - 1 ? ' disabled' : '') + '>' + icon('chevronDown') + '</button>' +
              '<button type="button" class="sideview-icon-btn" data-step-action="delete" aria-label="Delete step">' +
              icon('trash') + '</button></li>';
          }
          if (s.kind === 'join') {
            join = self.joinOptionsHtml(s);
            ruleRow = self.ruleRowHtml(s);
            colsRow = self.colsRowHtml(s);
            diag = self.joinDiagLine(s);
            // the style's note needs the join check's facts, which the line above may just have stored
            var styleNote = self.joinStyleNote(s);
            if (styleNote) { label += styleNote; title += styleNote; }
          } else if (s.kind === 'supp') {
            diag = self.suppDiagLine(s);
            if (diag) title = self.suppLineText(s);
          }
          return '<li class="sideview-step' + (on ? '' : ' is-disabled') + (diag ? ' has-diag' : '') +
            (s.kind === 'join' ? ' is-join' : '') + (ruleRow ? ' has-rule-row' : '') + (colsRow ? ' has-cols-row' : '') +
            '" data-step-id="' + escapeHtml(s.id) + '" id="' + escapeHtml(self.stepElId(s)) + '" tabindex="-1">' +
            '<input type="checkbox" class="sideview-step-toggle"' + (on ? ' checked' : '') +
            ' aria-label="Include step ' + (i + 1) + '" />' +
            '<span class="sideview-step-text" title="' + escapeHtml(title) + '">' +
            '<span class="sideview-step-table">' + escapeHtml(s.table || 'code') + '</span> ' +
            escapeHtml(label) + '</span>' + join +
            '<button type="button" class="sideview-icon-btn" data-step-action="up" aria-label="Move step up"' +
            (i === 0 ? ' disabled' : '') + '>' + icon('chevronUp') + '</button>' +
            '<button type="button" class="sideview-icon-btn" data-step-action="down" aria-label="Move step down"' +
            (i === n - 1 ? ' disabled' : '') + '>' + icon('chevronDown') + '</button>' +
            '<button type="button" class="sideview-icon-btn" data-step-action="delete" aria-label="Delete step">' +
            icon('trash') + '</button>' + ruleRow + colsRow + diag + '</li>';
        }).join('');
      }
      this.syncRuleRows();
    }
    var count = this.container.querySelector('.sideview-step-count');
    if (count) count.textContent = n === 1 ? '1 step' : n + ' steps';
    var undo = this.container.querySelector('[data-action="pipeline-undo"]');
    if (undo) undo.disabled = !p.canUndo();
    var redo = this.container.querySelector('[data-action="pipeline-redo"]');
    if (redo) redo.disabled = !p.canRedo();
    var pipeSel = this.container.querySelector('.sideview-pipe-select');
    if (pipeSel) pipeSel.value = p.pipe;
    var codeSel = this.container.querySelector('.sideview-code-select');
    if (codeSel) codeSel.value = p.style;
    if (this.activeDrawerTab === 'discrepancy') this.renderJoinCheck();

    // The drawer no longer pops open; the Drawer button shows the step count.
    var btn = this.container.querySelector('[data-action="toggle-drawer"]');
    if (btn && btn.classList) {
      var badge = btn.querySelector('.sideview-step-badge');
      if (!badge) {
        badge = document.createElement('span');
        badge.className = 'sideview-step-badge';
        btn.appendChild(badge);
      }
      badge.textContent = n ? String(n) : '';
      btn.classList.toggle('has-code', n > 0);
      btn.setAttribute('aria-label', n ? 'Drawer (' + n + ' pipeline step' + (n === 1 ? '' : 's') + ')' : 'Drawer');
    }
    this.renderDataModel();
    this.renderPointblank();
  };

  // ---- the Data model view (dm package) ----------------------------------------
  // The drawer's panel and the list view's section show what pipeline.dmCode() writes. It never
  // changes the pipeline or generatedCode. Table and column names are written with textContent only.

  /** {pending, code, notes}: pending until every join the model reads has its key check. */
  SideviewEngine.prototype.dataModel = function () {
    var self = this;
    var pending = false;
    this.pipeline.dmJoins().forEach(function (s) { if (!self.joinDiagFor(s)) pending = true; });
    var m = this.pipeline.dmCode(this.joinDiag);
    return { pending: pending, code: m.code, notes: m.notes };
  };

  // Insert only where the pipeline's own Insert Script exists and R can act on it:
  // not in a module (an untrusted client) and not in a widget.
  SideviewEngine.prototype.canInsertCode = function () {
    return this.options.mode !== 'embedded' && typeof this.options.ns !== 'string' &&
      !!this.container.querySelector('.sideview-drawer-actions [data-action="inject-script"]');
  };

  SideviewEngine.prototype.toggleDataModel = function (btn) {
    var panel = this.container.querySelector('.sideview-dm-panel');
    if (!panel) return;
    this.dmOpen = !this.dmOpen;
    panel.hidden = !this.dmOpen;
    if (btn) btn.setAttribute('aria-expanded', this.dmOpen ? 'true' : 'false');
    this.renderDataModel();
  };

  /** Bring the open panel and the list view's section up to date. */
  SideviewEngine.prototype.renderDataModel = function () {
    var panel = this.dmOpen ? this.container.querySelector('.sideview-dm-panel') : null;
    var section = this.listView ? this.listView.bodyFor('datamodel') : null;
    if (!panel && !section) return;
    var model = this.dataModel();
    if (panel) this.fillDataModel(panel, model);
    if (section) this.fillDataModel(section, model);
  };

  SideviewEngine.prototype.fillDataModel = function (host, model) {
    this.fillCodeView(host, model, {
      prefix: 'dm', pending: 'Checking joins...', empty: 'No tables to write.',
      copy: ['copy-dm', 'Copy data model code'], insert: ['insert-dm', 'Insert Script: data model code']
    });
  };

  // A code view (Data model, Validation rules), built once per host, then updated in place, so focus and
  // the Copy label stay. Its classes are sideview-<prefix>-*; all text is set with textContent.
  SideviewEngine.prototype.fillCodeView = function (host, model, spec) {
    var p = 'sideview-' + spec.prefix + '-';
    function make(parent, tag, cls) {
      var node = document.createElement(tag);
      node.className = cls;
      parent.appendChild(node);
      return node;
    }
    function setText(node, text) { if (node.textContent !== text) node.textContent = text; }
    var view = host.querySelector('.' + p + 'view');
    if (!view) {
      view = make(host, 'div', p + 'view');
      make(view, 'p', p + 'status').setAttribute('role', 'status');
      make(view, 'ul', p + 'notes');
      make(make(view, 'pre', 'sideview-code-block ' + p + 'pre'), 'code', p + 'code');
      var actions = make(view, 'div', p + 'actions');
      // the drawer has a Copy and an Insert Script of its own: the names say what these two take
      var buttons = [[spec.copy[0], 'Copy', 'sideview-btn', spec.copy[1]]];
      if (this.canInsertCode()) {
        buttons.push([spec.insert[0], 'Insert Script', 'sideview-btn sideview-btn-primary', spec.insert[1]]);
      }
      buttons.forEach(function (b) {
        var button = make(actions, 'button', b[2]);
        button.type = 'button';
        button.setAttribute('data-action', b[0]);
        button.textContent = b[1];
        button.setAttribute('aria-label', b[3]);
      });
    }
    var ready = !model.pending && model.code !== '';
    var status = view.querySelector('.' + p + 'status');
    setText(status, model.pending ? spec.pending : (!ready && !model.notes.length ? spec.empty : ''));
    status.hidden = !status.textContent;
    // with code, the notes are comment lines in it already; without, they say why there is none
    var notes = view.querySelector('.' + p + 'notes');
    var shown = !model.pending && !ready ? model.notes : [];
    while (notes.firstChild) notes.removeChild(notes.firstChild);
    shown.forEach(function (text) {
      var li = document.createElement('li');
      li.textContent = text;
      notes.appendChild(li);
    });
    notes.hidden = !shown.length;
    setText(view.querySelector('.' + p + 'code'), ready ? model.code : '');
    view.querySelector('.' + p + 'pre').hidden = !ready;
    view.querySelectorAll('.' + p + 'actions button').forEach(function (b) { b.disabled = !ready; });
  };

  SideviewEngine.prototype.copyDataModel = function (btn) {
    this.copyModelCode(btn, this.dataModel());
  };

  // ---- the Validation rules view (pointblank package) ---------------------------------
  // The drawer's panel and the list view's section show what pipeline.pointblankCode() writes, from the
  // counts it looks up: a rule check per key rule and per inspector rule, and a join check per declared
  // foreign key. Those join checks are asked for quietly (no join facts, no Strict, no announcement):
  // they are not pipeline joins. It never changes the pipeline or generatedCode.

  /** {pending, code, notes}: pending until every count the script marks is in (or failed). */
  SideviewEngine.prototype.pointblankModel = function () {
    var self = this;
    var pending = false;
    function need(x) { if (!x) pending = true; }
    // the drawn joins the keys come from, as the Data model view asks for them
    this.pipeline.dmJoins().forEach(function (s) { need(self.joinDiagFor(s)); });
    var model = this.pipeline.dmModel(this.joinDiag);
    var byName = {};
    model.tables.forEach(function (t) { byName[t.name] = t; });
    // a preview gives no count (the script has no mark for it): nothing to wait for
    model.tables.forEach(function (t) {
      if (t.card.partial) return;
      if (t.pk) {
        need(self.ruleCheckFor(t.name, t.pk, { kind: 'distinct' }));
        need(self.ruleCheckFor(t.name, t.pk, { kind: 'not_null' }));
      }
      t.uks.forEach(function (uk) { need(self.ruleCheckFor(t.name, uk, { kind: 'distinct' })); });
      t.fks.forEach(function (fk) {
        if (!fk.declared || !byName[fk.parent] || byName[fk.parent].card.partial) return;
        need(self.joinDiagFor({ table: fk.child, right: fk.parent,
          by: fk.cols.map(function (c, i) { return { left: c, right: fk.refs[i] }; }) }, { quiet: true }));
      });
    });
    this.rules.forEach(function (r) {
      var t = byName[r.table];
      if (!t || t.card.partial) return;
      var cols = ruleColumnsOf(r);
      var there = t.card.columns || [];
      if (!cols.length || cols.some(function (c) { return there.indexOf(c) < 0; })) return;
      need(self.ruleCheckFor(r.table, cols, r));
    });
    var m = this.pipeline.pointblankCode({ joins: this.joinDiag, rules: this.ruleChecks }, this.rules);
    return { pending: pending, code: m.code, notes: m.notes };
  };

  SideviewEngine.prototype.togglePointblank = function (btn) {
    var panel = this.container.querySelector('.sideview-pb-panel');
    if (!panel) return;
    this.pbOpen = !this.pbOpen;
    panel.hidden = !this.pbOpen;
    if (btn) btn.setAttribute('aria-expanded', this.pbOpen ? 'true' : 'false');
    this.renderPointblank();
  };

  /** Bring the open panel and the list view's section up to date. */
  SideviewEngine.prototype.renderPointblank = function () {
    var panel = this.pbOpen ? this.container.querySelector('.sideview-pb-panel') : null;
    var section = this.listView ? this.listView.bodyFor('pointblank') : null;
    if (!panel && !section) return;
    var model = this.pointblankModel();
    var spec = {
      prefix: 'pb', pending: 'Checking rules...', empty: 'No rules to write.',
      copy: ['copy-pb', 'Copy validation rules code'], insert: ['insert-pb', 'Insert Script: validation rules code']
    };
    if (panel) this.fillCodeView(panel, model, spec);
    if (section) this.fillCodeView(section, model, spec);
  };

  /** Copy a code view's text (a model from dataModel() or pointblankModel()). */
  SideviewEngine.prototype.copyModelCode = function (btn, model) {
    var self = this;
    if (model.pending || !model.code) return;
    copyText(model.code, btn.parentNode).then(function (copied) {
      if (!copied) {
        self.showToast('Copy failed. Select the code and press Ctrl+C.', 'error');
        return;
      }
      self.announce('Code copied.');
      btn.textContent = 'Copied!';
      setTimeout(function () { btn.textContent = 'Copy'; }, 1500);
    });
  };

  // Tables and columns currently on the canvas, for the builder selects.
  // ---- join diagnostics ------------------------------------------------------
  // Every join step gets a key check. The gadget asks R, which has the full
  // data (input `join_diagnostics_request` -> message `sideview_join_diagnostics`);
  // the htmlwidget holds the full data and computes it in the browser.

  SideviewEngine.prototype.joinDiagSig = function (s) {
    // the pipeline's signature: tables, key pairs and the date rule
    return this.pipeline.joinSig(s);
  };

  /**
   * The key check of a join step, from the cache or asked for (null while R has not answered). With
   * opts.quiet (a declared foreign key, not a pipeline join) the check only fills the cache: no join
   * facts, no Strict arguments, no announcement. A pipeline join that later reads a quiet check gets
   * those then; one that asks while a quiet check is on its way makes the reply a full one.
   */
  SideviewEngine.prototype.joinDiagFor = function (s, opts) {
    var quiet = !!(opts && opts.quiet);
    var sig = this.joinDiagSig(s);
    var hit = this.joinDiag[sig];
    if (hit) {
      if (!quiet && this.joinDiagQuiet[sig]) {
        // deleted first: applying the facts re-renders the pipeline, which reads this cache
        delete this.joinDiagQuiet[sig];
        this.applyJoinFacts(hit);
        this.announceJoinDiag(hit, s);
      }
      return hit;
    }
    if (this.joinDiagPending[sig]) {
      if (!quiet) this.joinDiagPending[sig] = true;
      return null;
    }
    var req = {
      id: sig, left: s.table, right: s.right,
      by: (s.by || []).map(function (p) { return { left: p.left, right: p.right }; })
    };
    if (s.rule) req.rule = JSON.parse(JSON.stringify(s.rule));
    else if (s.na_never) req.na_never = true;
    if (this.hasR()) {
      this.joinDiagPending[sig] = quiet ? 'quiet' : true;
      this.requestJoinDiag(req, 0);
      return null;
    }
    var d = this.localJoinDiagnostics(req);
    d.id = sig;
    // stored first: setJoinCheck re-renders the pipeline, which reads this cache
    this.joinDiag[sig] = d;
    if (quiet) {
      this.joinDiagQuiet[sig] = true;
      return d;
    }
    this.applyJoinFacts(d);
    this.announceJoinDiag(d, s);
    return d;
  };

  /** What the pipeline keeps of a key check: its join facts and the arguments Strict writes. */
  SideviewEngine.prototype.applyJoinFacts = function (d) {
    this.pipeline.setJoinFacts(d.id, d.error ? { dup_keys_y: 0, error: true } : { dup_keys_y: d.dup_keys_y, error: false });
    this.pipeline.setJoinCheck(d.id, d.error ? null : d.strict_args || null);
  };

  // Shiny.setInputValue appears only once the session connects; retry until then.
  SideviewEngine.prototype.requestJoinDiag = function (req, attempt) {
    var self = this;
    if (self.send('join_diagnostics_request', req)) return;
    if (attempt >= 40 || !this.container.isConnected) {
      var quiet = this.joinDiagPending[req.id] === 'quiet';
      delete this.joinDiagPending[req.id];
      this.joinDiag[req.id] = { id: req.id, error: 'The R session did not answer.' };
      if (quiet) {
        this.joinDiagQuiet[req.id] = true;
        this.renderPointblank();
        return;
      }
      this.pipeline.setJoinFacts(req.id, { dup_keys_y: 0, error: true });
      this.renderPipeline();
      return;
    }
    setTimeout(function () { self.requestJoinDiag(req, attempt + 1); }, 250);
  };

  // Key columns of a card as arrays (the widget has every row in the browser).
  SideviewEngine.prototype.cardColumns = function (name, cols, asMissing) {
    var el = this.container.querySelector('.sideview-card[data-card-name="' + cssEscape(name) + '"]');
    var vt = el && el._virtualTable;
    if (!vt) return { error: 'Table ' + name + ' is not on the canvas.' };
    var out = {};
    for (var k = 0; k < cols.length; k++) {
      var c = cols[k];
      var idx = vt.colNames.indexOf(c);
      if (idx < 0) return { error: 'Not in ' + name + ': ' + c };
      var vals = new Array(vt.totalRows);
      for (var i = 0; i < vt.totalRows; i++) vals[i] = vt.getCellValue(i, c, idx);
      // profiles, rules and reports count missing as R does; join and merge keys keep the value
      out[c] = asMissing ? vt.asMissing(c, vals) : vals;
    }
    var numeric = cols.filter(function (name) { return vt.filterType(name) === 'numeric'; });
    return { cols: out, types: vt.colTypes || {}, numeric: numeric };
  };

  SideviewEngine.prototype.localJoinDiagnostics = function (req) {
    var colsX = req.by.map(function (p) { return p.left; });
    var colsY = req.by.map(function (p) { return p.right; });
    // a date rule needs its columns' values and types too
    var rule = req.rule || null;
    if (rule) {
      global.SideviewPipeline.ruleSlots(rule.shape).forEach(function (sl) {
        var col = rule[sl.slot];
        var list = sl.side === 'x' ? colsX : colsY;
        if (typeof col === 'string' && list.indexOf(col) < 0) list.push(col);
      });
    }
    var x = this.cardColumns(req.left, colsX);
    var y = this.cardColumns(req.right, colsY);
    if (x.error || y.error) return { error: x.error || y.error };
    return global.SideviewPipeline.joinDiagnostics(x.cols, y.cols, req.by, {
      xName: req.left, yName: req.right, xTypes: x.types, yTypes: y.types, rule: rule,
      xNumeric: x.numeric, yNumeric: y.numeric,
      naNever: req.na_never === true
    });
  };

  SideviewEngine.prototype.onJoinDiagnostics = function (data) {
    if (!data || !data.id) return;
    // a reply to a check the engine no longer waits for (the table was replaced meanwhile) is stale
    var pending = this.joinDiagPending[data.id];
    if (!pending) return;
    delete this.joinDiagPending[data.id];
    // a quiet check (a declared foreign key): only the cache and the Validation rules view take it
    if (pending === 'quiet') {
      if (data.error) {
        this.joinDiag[data.id] = { id: data.id, error: String(data.error) };
      } else {
        ['by', 'unmatched_x', 'unmatched_y', 'type_issues', 'warnings', 'hints'].forEach(function (k) {
          data[k] = asArray(data[k]);
        });
        this.joinDiag[data.id] = data;
      }
      this.joinDiagQuiet[data.id] = true;
      this.renderPointblank();
      this.scheduleSnapshot();
      return;
    }
    // a check that could not run (a missing column, a rule that does not hold) is an error state:
    // the message, no counts, and nothing for Strict to use
    if (data.error) {
      this.joinDiag[data.id] = { id: data.id, error: String(data.error) };
      this.pipeline.setJoinFacts(data.id, { dup_keys_y: 0, error: true });
      this.pipeline.setJoinCheck(data.id, null);
      this.renderPipeline();
      this.renderJoinCheck();
      this.listHook('onJoinDiag', data.id, this.joinDiag[data.id]);
      this.scheduleSnapshot();
      return;
    }
    ['by', 'unmatched_x', 'unmatched_y', 'type_issues', 'warnings', 'hints'].forEach(function (k) {
      data[k] = asArray(data[k]);
    });
    this.joinDiag[data.id] = data;
    this.pipeline.setJoinFacts(data.id, { dup_keys_y: data.dup_keys_y, error: false });
    this.pipeline.setJoinCheck(data.id, data.strict_args || null);
    var step = this.pipeline.steps.filter(function (s) { return s.kind === 'join'; })
      .filter(function (s) { return this.joinDiagSig(s) === data.id; }, this)[0];
    this.announceJoinDiag(data, step);
    this.renderPipeline();
    this.renderJoinCheck();
    this.listHook('onJoinDiag', data.id, data);
    this.scheduleSnapshot();
  };

  // A toast for a risky join, once per set of keys.
  SideviewEngine.prototype.announceJoinDiag = function (d, step) {
    // The first sentence is spoken only for a check the user is waiting for: the join just added or the
    // one shown in the Discrepancy tab, and only once; the toast then stays quiet (one event, one voice).
    var speak = !!(d && step && !this._annDestroyed &&
      (this._annWatch[step.id] || this.joinCheckStepId === step.id));
    if (speak) {
      delete this._annWatch[step.id];
      try {
        this.announce(global.SideviewPipeline.sayJoin(d, step.table, step.right)[0]);
      } catch (e) { speak = false; }
    }
    if (!d || d.error || d.status === 'ok') return;
    var msg = (d.type_issues && d.type_issues[0]) || (d.warnings && d.warnings[0]);
    if (!msg) return;
    var pair = step ? step.table + ' → ' + step.right + ': ' : '';
    this.showToast(pair + msg, d.status === 'error' ? 'danger' : 'warning', null, { silent: speak });
  };

  SideviewEngine.prototype.cardElByName = function (name) {
    return this.container.querySelector('.sideview-card[data-card-name="' + cssEscape(name) + '"]');
  };

  SideviewEngine.prototype.joinDiagLine = function (s) {
    var d = this.joinDiagFor(s);
    if (!d) {
      var whole = isFullLazy(this.cardElByName(s.table)) || isFullLazy(this.cardElByName(s.right));
      return '<span class="sideview-step-diag is-pending">' + (whole ? 'Checking the whole table…' : 'Checking keys…') + '</span>';
    }
    if (d.error) {
      return '<span class="sideview-step-diag is-pending" title="' + escapeHtml(d.error) + '">Key check unavailable</span>';
    }
    var text = global.SideviewPipeline.describeDiagnostics(d, s.type, s.table);
    if (d.status === 'error') text = 'Key types differ · ' + text;
    return '<button type="button" class="sideview-step-diag is-' + d.status + '" data-step-action="diag"' +
      ' title="Show the join check">' + icon(d.status === 'ok' ? 'check' : 'alert') +
      '<span>' + escapeHtml(text) + '</span></button>';
  };

  SideviewEngine.prototype.showJoinCheck = function (stepId) {
    this.joinCheckStepId = stepId;
    this.reportFocus = { kind: 'join', id: stepId };
    this.activateDrawerTab('discrepancy');
    this.renderJoinCheck();
    var s = this.pipeline.find(stepId);
    if (s && s.by && s.by.length) {
      this.send('discrepancy_check', {
        table1: s.table, col1: s.by[0].left, table2: s.right, col2: s.by[0].right
      });
    }
  };

  /** Full join report at the top of the Discrepancy tab (selected or last join). */
  SideviewEngine.prototype.renderJoinCheck = function () {
    var box = this.container.querySelector('.sideview-joincheck');
    if (!box) return;
    var self = this;
    this._deriveOffers = {};
    // the merge check when it was shown last (or when there is no join to show)
    var supps = this.pipeline.steps.filter(function (x) { return x.kind === 'supp'; });
    var focus = this.reportFocus;
    var supp = focus && focus.kind === 'supp' ? supps.filter(function (x) { return x.key === focus.id; })[0] : null;
    var joins = this.pipeline.steps.filter(function (s) { return s.kind === 'join'; });
    if (!supp && !joins.length && supps.length) supp = supps[supps.length - 1];
    if (supp) { this.renderSuppCheck(box, supp); return; }
    var s = joins.filter(function (j) { return j.id === self.joinCheckStepId; })[0] || joins[joins.length - 1];
    box.className = 'sideview-joincheck';
    box.setAttribute('data-report', 'join');
    if (!s) { box.innerHTML = ''; box.removeAttribute('data-report'); return; }
    var d = this.joinDiagFor(s);
    var esc = escapeHtml;
    if (!d) {
      var whole = isFullLazy(this.cardElByName(s.table)) || isFullLazy(this.cardElByName(s.right));
      box.innerHTML = whole ? '<p class="sideview-joincheck-title">Checking the whole table…</p>' :
        '<p class="sideview-joincheck-title">Checking keys for ' + esc(s.table) + ' and ' + esc(s.right) + '…</p>';
      return;
    }
    if (d.error) {
      box.innerHTML = '<p class="sideview-joincheck-title">Join check unavailable</p><p>' + esc(d.error) + '</p>';
      return;
    }
    box.classList.add('is-' + d.status);
    var fmt = global.SideviewPipeline.fmtN;
    var pct = function (p) { return (100 * p).toFixed(1) + '%'; };
    var by = d.by.map(function (p) { return p.left === p.right ? p.left : p.left + ' = ' + p.right; }).join(', ');
    var list = function (items, cls) {
      return items.length ? '<ul class="sideview-joincheck-list ' + cls + '">' +
        items.map(function (t) { return '<li>' + esc(t) + '</li>'; }).join('') + '</ul>' : '';
    };
    var keys = function (vals) {
      return vals.map(function (v) { return '<code>' + esc(v) + '</code>'; }).join(', ');
    };
    var hints = d.hints.map(function (h) {
      var gain = [];
      if (h.extra_x > 0) gain.push(fmt(h.extra_x) + ' more ' + s.table + ' rows');
      if (h.extra_y > 0) gain.push(fmt(h.extra_y) + ' more ' + s.right + ' rows');
      return h.label + ' would match ' + gain.join(' and ') + '.';
    });
    var rule = d.rule || null;
    var ruleText = rule ? global.SideviewPipeline.ruleLabel(rule, d.rule_kind) : '';
    var hasDrops = !!rule && d.rule_dropped_x !== undefined && d.rule_dropped_y !== undefined;
    var rowTypes = global.SideviewPipeline.JOIN_TYPES;
    var rowUnknown = rowTypes.some(function (j) { return d.rows[j] === undefined; });
    // "Missing keys never match": ends the missing-keys warning, or stands alone when the flag is on
    // and there is none. A rule writes its own na_matches.
    var naButton = s.rule ? '' : '<button type="button" class="sideview-btn sideview-nanever-btn" data-action="na-never"' +
      ' data-step-id="' + esc(s.id) + '">' + (s.na_never ? 'Let missing keys match' : 'Missing keys never match') +
      '</button>';
    var naAt = -1;
    d.warnings.forEach(function (t, i) { if (naAt < 0 && /^Missing keys \(/.test(t)) naAt = i; });
    var warnings = d.warnings.length ? '<ul class="sideview-joincheck-list sideview-joincheck-warnings">' +
      d.warnings.map(function (t, i) { return '<li>' + esc(t) + (i === naAt && naButton ? ' ' + naButton : '') + '</li>'; })
        .join('') + '</ul>' : '';
    var naAlone = naAt < 0 && s.na_never && naButton ? '<p>' + naButton + '</p>' : '';
    var html = [
      '<p class="sideview-joincheck-title">Join check: <code>' + esc(s.table) + '</code> → <code>' +
        esc(s.right) + '</code> by <code>' + esc(by) + '</code>' +
        (ruleText ? ' <span class="sideview-joincheck-rule">· ' + esc('rule: ' + ruleText) + '</span>' : '') + '</p>',
      // the check only saw part of a table when it ran on fewer rows than the table has
      basisNoteHtml([
        { n: d.n_x, total: tableRows(this.cardElByName(s.table)), name: s.table },
        { n: d.n_y, total: tableRows(this.cardElByName(s.right)), name: s.right }
      ]),
      list(d.type_issues, 'sideview-joincheck-errors'),
      warnings,
      naAlone,
      // R-only field: key-check notes from the CDISC catalogue (the widget's diagnostics never carry it)
      (Array.isArray(d.cdisc_notes) && d.cdisc_notes.length)
        ? '<p class="sideview-joincheck-cdisc-title">CDISC</p>' + list(d.cdisc_notes, 'sideview-joincheck-cdisc') : '',
      '<dl class="sideview-joincheck-stats">',
      '<dt>Relationship</dt><dd>' + esc(d.relationship) + '</dd>',
      '<dt>' + esc(s.table) + ' rows matched</dt><dd>' + fmt(d.matched_x) + ' of ' + fmt(d.n_x) + ' (' + pct(d.match_rate_x) + ')</dd>',
      '<dt>' + esc(s.right) + ' rows matched</dt><dd>' + fmt(d.matched_y) + ' of ' + fmt(d.n_y) + ' (' + pct(d.match_rate_y) + ')</dd>',
      hasDrops ? '<dt class="sideview-joincheck-dropped" title="Rows that match on the key but not the rule">Dropped by the rule</dt>' +
        '<dd title="Rows that match on the key but not the rule">' + fmt(d.rule_dropped_x) + ' ' + esc(s.table) +
        ' rows / ' + fmt(d.rule_dropped_y) + ' ' + esc(s.right) + ' rows</dd>' : '',
      '<dt>Distinct keys</dt><dd>' + fmt(d.distinct_x) + ' / ' + fmt(d.distinct_y) + ' (' + fmt(d.distinct_matched) + ' shared)</dd>',
      '<dt>Repeated keys</dt><dd>' + fmt(d.dup_keys_x) + ' / ' + fmt(d.dup_keys_y) + '</dd>',
      '<dt>Missing keys</dt><dd>' + fmt(d.na_x) + ' / ' + fmt(d.na_y) + ' rows</dd>',
      '</dl>',
      this.deriveOffersHtml(d.derive_offers),
      '<table class="sideview-joincheck-rows"><thead><tr><th scope="col">Join type</th><th scope="col">Rows</th></tr></thead><tbody>',
      global.SideviewPipeline.JOIN_TYPES.map(function (j) {
        var known = d.rows[j] !== undefined;
        return '<tr' + (j === s.type ? ' class="is-current"' : '') + '><td>' + j + '</td>' + (known ? '<td>' + fmt(d.rows[j]) + '</td>' :
          '<td title="Unknown for right and full joins with a nearest match">-</td>') + '</tr>';
      }).join(''),
      '</tbody></table>',
      rowUnknown ? '<p class="sideview-joincheck-note">Unknown for right and full joins with a nearest match</p>' : '',
      '<p class="sideview-joincheck-strict">' + esc(this.strictLine(d, s)) + '</p>',
      this.mergedLine(s) ? '<p class="sideview-joincheck-merged">' + esc(this.mergedLine(s)) + '</p>' : '',
      d.unmatched_x.length ? '<p>Not in ' + esc(s.right) + ': ' + keys(d.unmatched_x) + '</p>' : '',
      d.unmatched_y.length ? '<p>Not in ' + esc(s.table) + ': ' + keys(d.unmatched_y) + '</p>' : '',
      hints.length ? '<p>Possible fixes:</p>' + list(hints, 'sideview-joincheck-hints') : ''
    ];
    // a redraw keeps the focus on the button; after a press the new one takes it, once the check is
    // back, unless the user has moved on
    var had = box.querySelector('[data-action="na-never"]');
    var keep = !!had && had === document.activeElement;
    box.innerHTML = html.join('');
    var again = box.querySelector('[data-action="na-never"]');
    if (!again) return;
    var active = document.activeElement;
    if (keep || (this._naFocus === s.id && (!active || active === document.body || box.contains(active)))) {
      again.focus();
    }
    if (this._naFocus === s.id) this._naFocus = null;
  };

  /** Turn a join step's "Missing keys never match" on or off; the key check reruns under its new signature. */
  SideviewEngine.prototype.toggleNaNever = function (stepId) {
    var step = this.pipeline.find(stepId);
    if (!step) return;
    this._naFocus = step.id;
    this.pipeline.setNaNever(step.id, !step.na_never);
  };

  /**
   * The style's note on a join's step line: ` · derive_vars_merged()`, ` · dplyr: <reason>` or, when R
   * says admiral is too old or missing, ` · needs admiral 1.1.0 or later to run`. '' in the dplyr style
   * and while the join check is pending. Only an explicit false from R says admiral is missing.
   */
  SideviewEngine.prototype.joinStyleNote = function (s) {
    if (this.pipeline.style !== 'pharmaverse') return '';
    var m = this.pipeline.mergedFor(s);
    if (m.ok) {
      var d = this.joinDiag[this.joinDiagSig(s)];
      return d && d.admiral_installed === false ? ' · needs admiral 1.1.0 or later to run' : ' · derive_vars_merged()';
    }
    return m.reason ? ' · dplyr: ' + m.reason : '';
  };

  /** The join check panel's derive_vars_merged() line (pharmaverse style, a join it may apply to); '' otherwise. */
  SideviewEngine.prototype.mergedLine = function (s) {
    if (this.pipeline.style !== 'pharmaverse') return '';
    var m = this.pipeline.mergedFor(s);
    if (m.rule === 'type' || m.rule === 'pending' || m.rule === 'style') return '';
    return 'derive_vars_merged(): ' + (m.ok ? 'yes' : 'no, ' + m.reason);
  };

  /** What Strict would write for the step's join type, or why it would write less (or nothing). */
  SideviewEngine.prototype.strictLine = function (d, s) {
    var fmt = global.SideviewPipeline.fmtN;
    if (s.type === 'semi_join' || s.type === 'anti_join') return 'Strict does not apply to semi and anti joins.';
    var applies = this.pipeline.strictApplies(s);
    if (!applies.ok) return applies.reason;
    var entry = d.strict_args && d.strict_args[s.type];
    if (!entry) return 'Strict needs at least one match.';
    var text = 'Strict would write: relationship = "' + entry.relationship + '"';
    if (entry.unmatched) return text + ', unmatched = "' + entry.unmatched + '"';
    var lostX = d.n_x - d.matched_x, lostY = d.n_y - d.matched_y;
    var nx = fmt(lostX) + ' ' + s.table + ' rows', ny = fmt(lostY) + ' ' + s.right + ' rows';
    var why = s.type === 'left_join' ? 'unmatched left out: ' + ny + ' would be dropped' :
      s.type === 'right_join' ? 'unmatched right out: ' + nx + ' would be dropped' :
      (lostX > 0 && lostY > 0 ? nx + ' and ' + ny : lostX > 0 ? nx : ny) + ' would be dropped';
    return text + '; ' + why;
  };

  // ---- SUPP-- merge (design 2026-11-03) ---------------------------------------
  // A tagged SUPP card gets a Merge into button. The gadget and modules ask R for the merge check
  // (input `supp_check_request` -> message `sideview_supp_check`); the widget checks its own rows
  // with SideviewPipeline.suppCheck(). A reply adds (or replaces) the supp step on the parent's chain.

  var SUPP_NEEDS = ['USUBJID', 'IDVAR', 'IDVARVAL', 'QNAM', 'QVAL'];

  function suppKeyOf(table, supp) { return JSON.stringify(['supp', table, supp]); }

  function suppIsTag(tag) {
    if (!tag || !tag.domain) return false;
    var d = String(tag.domain).toUpperCase();
    return /^SUPP[A-Z]{2}$/.test(d) || d === 'SUPPQUAL';
  }

  SideviewEngine.prototype.suppIsTag = function (tag) { return suppIsTag(tag); };

  function suppCount(n, one, many) {
    var v = Number(n) || 0;
    return global.SideviewPipeline.fmtN(v) + ' ' + (v === 1 ? one : many);
  }

  // The plan part of a step or a check's plan: what supp_check_request carries as JSON text.
  function suppPlanOf(x) {
    x = x || {};
    return { keys: asArray(x.keys), idvars: asArray(x.idvars), qnams: asArray(x.qnams), rdomain_col: !!x.rdomain_col };
  }

  // A reply from R (or the JS twin) with list fields as arrays, whatever jsonlite made of them.
  function suppNormalize(d) {
    d = Object.assign({}, d);
    ['clashes', 'two_level', 'orphan_samples', 'columns', 'preview'].forEach(function (k) { d[k] = asArray(d[k]); });
    d.clashes = d.clashes.map(String);
    d.two_level = d.two_level.map(String);
    d.repeats = Object.assign({ n: 0 }, d.repeats || {});
    d.repeats.samples = asArray(d.repeats.samples);
    d.bad_idvarval = Object.assign({ n: 0 }, d.bad_idvarval || {});
    d.bad_idvarval.samples = asArray(d.bad_idvarval.samples);
    d.drift = d.drift && typeof d.drift === 'object' ? { stale: d.drift.stale === true, reasons: asArray(d.drift.reasons) }
      : { stale: false, reasons: [] };
    d.plan = suppPlanOf(d.plan);
    return d;
  }

  var COMBINE_PREP0 = { rdomain: false, idvar_na: false };

  /**
   * The combine_supp field the pipeline keeps for a stored merge check (null: none to keep).
   * An {error} check and a stale one (drift) are not ok, with the reason the step line shows.
   * A reply without the field (an older R) keeps none, so the code stays dplyr.
   */
  function combineSuppOf(d) {
    if (!d) return null;
    if (d.error) return { ok: false, reason: String(d.error), prep: COMBINE_PREP0, installed: null };
    var f = d.combine_supp && typeof d.combine_supp === 'object' ? d.combine_supp : null;
    if (d.drift && d.drift.stale) {
      return { ok: false, reason: 'Merge needs refreshing', prep: (f && f.prep) || COMBINE_PREP0,
        installed: f && f.installed !== undefined ? f.installed : null };
    }
    return f;
  }

  /** Keep the pipeline's combine_supp field for the key in step with this.suppChecks[key]. */
  SideviewEngine.prototype.syncSuppCombine = function (key) {
    this.pipeline.setSuppCheck(key, combineSuppOf(this.suppChecks[key]));
  };

  /** The one way to store a merge check: the pipeline hears of it at once, so the code is composed from it. */
  SideviewEngine.prototype.storeSuppCheck = function (key, d) {
    this.suppChecks[key] = d;
    this.syncSuppCombine(key);
  };


  /** The column names a card holds (its virtual table, else its header ports). */
  SideviewEngine.prototype.cardColNames = function (name) {
    var el = this.cardElByName(name);
    if (!el) return null;
    var vt = el._virtualTable;
    if (vt && vt.colNames) return vt.colNames.slice();
    var out = [];
    el.querySelectorAll('.sideview-col-port').forEach(function (port) {
      if (port.dataset && port.dataset.colName !== undefined && out.indexOf(port.dataset.colName) < 0) {
        out.push(port.dataset.colName);
      }
    });
    // no virtual table and no ports yet: the columns are not known (an empty list would read as none)
    return out.length ? out : null;
  };

  /**
   * What the Merge into button of a SUPP card offers: {targets: [{rdomain, card, name, reason}], rdomain}.
   * A target's `reason` (why it cannot merge) is null when it can.
   */
  SideviewEngine.prototype.suppTargets = function (meta) {
    var self = this;
    var tag = meta && meta.cdisc;
    var domain = String(tag.domain).toUpperCase();
    var own = /^SUPP[A-Z]{2}$/.test(domain) ? domain.slice(4) : (asArray(tag.rdomains)[0] || 'the parent');
    var suppCols = this.cardColNames(meta.name) || [];
    var missing = SUPP_NEEDS.filter(function (c) { return suppCols.indexOf(c) < 0; })[0];
    var targets = [];
    asArray(tag.merge_targets).forEach(function (tg) {
      if (!tg || !tg.card) return;
      var pm = self.cards.get(String(tg.card));
      if (!pm || pm.id === meta.id) return;
      var pCols = self.cardColNames(pm.name) || [];
      var reason = missing ? meta.name + ' has no ' + missing + ' column'
        : pCols.indexOf('USUBJID') < 0 ? pm.name + ' has no USUBJID column' : null;
      targets.push({ rdomain: String(tg.rdomain || ''), card: pm.id, name: pm.name, reason: reason });
    });
    return { targets: targets, rdomain: own, missing: missing || null };
  };

  /** Add, update or remove the Merge into button of a card (only a tagged SUPP card has one). */
  SideviewEngine.prototype.renderSuppButton = function (meta) {
    var el = meta && meta.element;
    if (!el) return;
    var old = el.querySelector('[data-action="supp-merge"]');
    if (!suppIsTag(meta.cdisc)) {
      if (old) old.remove();
      return;
    }
    var actions = el.querySelector('.sideview-card-header .sideview-card-actions') || el.querySelector('.sideview-card-actions');
    if (!actions) return;
    var info = this.suppTargets(meta);
    var ts = info.targets;
    var label = ts.length > 1 ? 'Merge into...' : 'Merge into ' + (ts.length ? ts[0].rdomain : info.rdomain);
    var reason = null;
    if (!ts.length) reason = info.missing ? meta.name + ' has no ' + info.missing + ' column' : 'No ' + info.rdomain + ' card on the canvas';
    else if (ts.every(function (t) { return t.reason; })) reason = ts[0].reason;
    var btn = old;
    if (!btn) {
      btn = document.createElement('button');
      btn.setAttribute('type', 'button');
      btn.className = 'sideview-icon-btn sideview-supp-btn';
      btn.setAttribute('data-action', 'supp-merge');
      btn.setAttribute('data-sv-icon', 'merge');
      btn.innerHTML = icon('merge');
      var span = document.createElement('span');
      span.className = 'sideview-supp-label';
      btn.appendChild(span);
      actions.insertBefore(btn, actions.firstElementChild || actions.children && actions.children[0] || null);
    }
    var lab = btn.querySelector('.sideview-supp-label');
    if (lab) lab.textContent = label;
    btn.setAttribute('aria-label', label);
    if (ts.length > 1) btn.setAttribute('aria-haspopup', 'menu');
    else btn.removeAttribute('aria-haspopup');
    btn.disabled = !!reason;
    if (reason) btn.setAttribute('disabled', '');
    else btn.removeAttribute('disabled');
    btn.title = reason || (ts.length > 1 ? 'Merge ' + meta.name + ' into a parent card (one column per QNAM)'
      : 'Merge ' + meta.name + ' into ' + ts[0].name + ' (one column per QNAM)');
  };

  SideviewEngine.prototype.refreshSuppButtons = function () {
    var self = this;
    if (!this.cards) return;
    this.cards.forEach(function (m) { self.renderSuppButton(m); });
  };

  /** A Merge into click: one target merges, several open the menu. */
  SideviewEngine.prototype.onSuppButton = function (btn) {
    if (!btn || btn.disabled) return;
    var cardEl = btn.closest('.sideview-card');
    var meta = cardEl ? this.cards.get(cardEl.dataset.cardId) : null;
    if (!meta || !suppIsTag(meta.cdisc)) return;
    var all = this.suppTargets(meta).targets;
    var ts = all.filter(function (t) { return !t.reason; });
    if (!ts.length) return;
    if (ts.length === 1 && all.length === 1) {
      this.mergeSupp(meta.name, ts[0].name, ts[0].rdomain);
      return;
    }
    this.openSuppMenu(btn, meta);
  };

  /** The target menu of a SUPPQUAL card with several parents on the canvas. */
  SideviewEngine.prototype.openSuppMenu = function (btn, meta) {
    var self = this;
    var existing = this._activePopover;
    if (existing) {
      var same = existing._sourceBtn === btn;
      if (existing._closePopover) existing._closePopover();
      if (same) return;
    }
    var menu = document.createElement('div');
    menu.className = 'sideview-supp-menu';
    menu.setAttribute('role', 'menu');
    menu.setAttribute('aria-label', 'Merge ' + meta.name + ' into');
    menu._sourceBtn = btn;
    menu._sideviewOwner = this;
    this.suppTargets(meta).targets.forEach(function (t) {
      var item = document.createElement('button');
      item.setAttribute('type', 'button');
      item.className = 'sideview-supp-menu-item';
      item.setAttribute('role', 'menuitem');
      item.setAttribute('data-action', 'supp-merge-target');
      item.setAttribute('data-supp-card', meta.name);
      item.setAttribute('data-supp-parent', t.name);
      item.setAttribute('data-supp-target', t.card);
      item.setAttribute('data-rdomain', t.rdomain);
      item.textContent = t.rdomain;
      item.title = t.reason || 'Merge ' + meta.name + ' into ' + t.name;
      if (t.reason) { item.disabled = true; item.setAttribute('disabled', ''); }
      menu.appendChild(item);
    });
    var onDoc = function (evt) {
      var t = evt.target;
      if (!(menu.contains && menu.contains(t)) && t !== btn && !(btn.contains && btn.contains(t))) close();
    };
    var timer = setTimeout(function () { document.addEventListener('mousedown', onDoc, true); }, 10);
    function close() {
      clearTimeout(timer);
      document.removeEventListener('mousedown', onDoc, true);
      if (menu.parentNode) menu.remove();
      if (self._activePopover === menu) self._activePopover = null;
    }
    menu._closePopover = close;
    var host = this.overlay || this.container;
    host.appendChild(menu);
    this._activePopover = menu;
    function reposition() {
      if (!menu.parentNode) return;
      var b = btn.getBoundingClientRect(), h = host.getBoundingClientRect();
      var w = menu.offsetWidth || 120;
      var hostW = host.clientWidth || h.width || 800;
      menu.style.left = Math.max(8, Math.min(hostW - w - 8, b.right - h.left - w)) + 'px';
      menu.style.top = (b.bottom - h.top + 4) + 'px';
    }
    menu._reposition = reposition;
    reposition();
  };

  /** The RDOMAIN a parent card stands for in a SUPP card's merge targets. */
  SideviewEngine.prototype.suppRdomain = function (suppName, parentName) {
    var sm = this.cardMetaByName(suppName), pm = this.cardMetaByName(parentName);
    var tag = sm && sm.cdisc;
    var hit = pm && tag ? asArray(tag.merge_targets).filter(function (t) { return t && t.card === pm.id; })[0] : null;
    if (hit && hit.rdomain) return String(hit.rdomain);
    var d = tag && tag.domain ? String(tag.domain).toUpperCase() : String(suppName).toUpperCase();
    return /^SUPP[A-Z]{2}$/.test(d) ? d.slice(4) : null;
  };

  /** The button, menu and Auto Map flow: check the merge, then add the step from the reply. */
  SideviewEngine.prototype.mergeSupp = function (suppName, parentName, rdomain) {
    return this.requestSuppCheck(parentName, suppName, null,
      { mode: 'add', rdomain: rdomain || this.suppRdomain(suppName, parentName) });
  };

  /**
   * Ask for a merge check of `suppName` into `parentName`. With `plan` (a supp step or a check's plan)
   * it is a re-check: drift is measured against it. R answers in the gadget and modules; the widget
   * computes it here. The latest request id per step key is kept in this.suppReq; older replies are dropped.
   */
  SideviewEngine.prototype.requestSuppCheck = function (parentName, suppName, plan, opts) {
    opts = opts || {};
    var key = suppKeyOf(parentName, suppName);
    // 'peek': a check for the list view with no step to keep it on: nothing is stored
    var mode = opts.mode || (plan ? 'check' : 'add');
    var rdomain = opts.rdomain || this.suppRdomain(suppName, parentName);
    var id = 'supp' + (++this._suppSeq);
    this.suppReq[key] = id;
    this.suppPending[id] = { key: key, parent: parentName, supp: suppName, rdomain: rdomain, mode: mode, quiet: !!opts.quiet,
      list: !!opts.list };
    if (this.hasR()) {
      var req = { id: id, parent: parentName, supp: suppName };
      // a named object as JSON text: R reads it with jsonlite (an unnamed plan would be dropped)
      if (plan) req.plan = JSON.stringify(suppPlanOf(plan));
      // the step's (or the button's) RDOMAIN, a hint only: R takes it when the SUPP card's tags allow
      // it (or the card has no tags, cdisc = FALSE), so a re-check does not fall back to the name
      if (rdomain) req.rdomain = String(rdomain);
      this.sendSuppRequest(req, 0);
      return id;
    }
    var d = this.localSuppCheck(parentName, suppName, rdomain, plan);
    d.id = id;
    // answered inside the render that asked: that render draws the result
    this._suppSync = (this._suppSync || 0) + 1;
    try { this.onSuppCheck(d); } finally { this._suppSync -= 1; }
    return id;
  };

  // Shiny.setInputValue appears only once the session connects; retry until then.
  SideviewEngine.prototype.sendSuppRequest = function (req, attempt) {
    var self = this;
    if (this.send('supp_check_request', req)) return;
    if (attempt >= 40 || !this.container.isConnected) {
      // the first attempt runs inside the render that asked: answer after it
      var self0 = this;
      setTimeout(function () { self0.onSuppCheck({ id: req.id, error: 'The R session is not connected.' }); }, 0);
      return;
    }
    setTimeout(function () { self.sendSuppRequest(req, attempt + 1); }, 250);
  };

  /** Rows of a card as objects, with its column names and R classes (the widget holds every row). */
  SideviewEngine.prototype.cardRows = function (name) {
    var cols = this.cardColNames(name);
    if (!cols) return { error: 'Table ' + name + ' is not on the canvas.' };
    var x = this.cardColumns(name, cols);
    if (x.error) return x;
    var n = cols.length ? x.cols[cols[0]].length : 0;
    var rows = new Array(n);
    for (var i = 0; i < n; i++) {
      var o = {};
      for (var k = 0; k < cols.length; k++) o[cols[k]] = x.cols[cols[k]][i];
      rows[i] = o;
    }
    return { rows: rows, cols: cols, types: x.types || {} };
  };

  SideviewEngine.prototype.localSuppCheck = function (parentName, suppName, rdomain, plan) {
    var p = this.cardRows(parentName), s = this.cardRows(suppName);
    if (p.error || s.error) return { error: p.error || s.error };
    var pm = this.cardMetaByName(parentName), sm = this.cardMetaByName(suppName);
    var pel = this.cardElByName(parentName), sel = this.cardElByName(suppName);
    var lazyOf = function (name, el) {
      return el && el.dataset && el.dataset.lazy ? { name: name, kind: String(el.dataset.lazy) } : null;
    };
    // the first lazy table, the parent before the SUPP card (R names it so); a preview-only card
    // (lazy, truncated or capped) is checked on its rows alone
    var lazy = lazyOf(parentName, pel) || lazyOf(suppName, sel);
    var preview = rowsBasis(pel) === 'preview' || rowsBasis(sel) === 'preview';
    // the double columns the widget's JSON cannot give back exactly, per card (R's col_inexact); a
    // card without the list gives none, and combine_supp() then trusts no double column of it
    var inexactOf = function (m) { return m && m.colInexact !== undefined && m.colInexact !== null ? asArray(m.colInexact) : undefined; };
    return global.SideviewPipeline.suppCheck(p.rows, s.rows, {
      parentName: parentName, suppName: suppName, rdomain: rdomain,
      parentTypes: p.types, parentCols: p.cols, suppTypes: s.types, suppCols: s.cols,
      plan: plan ? suppPlanOf(plan) : null,
      rounded: true, inexact: { parent: inexactOf(pm), supp: inexactOf(sm) },
      lazy: lazy, preview: preview
    });
  };

  /**
   * The browser's part of the clash rule (design §8): a QNAM that the parent's chain already has at
   * the step (an earlier mutate, rename or merge) or that an earlier enabled merge into the same parent
   * adds is a clash too, and the check's status becomes error. `last`: the step is (re)added last.
   */
  SideviewEngine.prototype.widenSuppClashes = function (d, table, key, last) {
    var qn = d.plan.qnams.map(function (q) { return q && q.qnam !== undefined && q.qnam !== null ? String(q.qnam) : ''; });
    var steps = this.pipeline.steps;
    var at = -1;
    for (var i = 0; i < steps.length; i++) if (steps[i].key === key) at = i;
    var known = this.pipeline.columnsBefore(table, this.cardColNames(table) || [], key, last) || [];
    steps.forEach(function (s, j) {
      if (s.kind !== 'supp' || s.table !== table || s.key === key || s.enabled === false) return;
      if (!last && at >= 0 && j > at) return;
      (s.qnams || []).forEach(function (q) { if (known.indexOf(q.qnam) < 0) known.push(q.qnam); });
    });
    var added = false;
    qn.forEach(function (q) {
      if (q && known.indexOf(q) >= 0 && d.clashes.indexOf(q) < 0) { d.clashes.push(q); added = true; }
    });
    if (added) {
      d.status = 'error';
      // the merge now stops (rule 1): the field says so, whatever the check answered
      var was = d.combine_supp || null;
      d.combine_supp = { ok: false, reason: global.SideviewPipeline.combineSuppStopReason(d, table),
        prep: (was && was.prep) || COMBINE_PREP0, installed: was ? was.installed : null };
    }
    return d;
  };

  /** A sideview_supp_check reply (from R, or the widget's own check). */
  SideviewEngine.prototype.onSuppCheck = function (data) {
    if (!data || data.id === undefined || data.id === null) return;
    var id = String(data.id);
    var ctx = this.suppPending[id];
    if (!ctx) return;
    delete this.suppPending[id];
    // only the latest request for a step counts
    if (this.suppReq[ctx.key] !== id) return;
    delete this.suppReq[ctx.key];
    var P = global.SideviewPipeline;
    if (data.error) {
      var msg = String(data.error);
      if (ctx.mode === 'add' || ctx.mode === 'peek') {
        if (ctx.mode === 'add') this.showToast('Merge ' + ctx.supp + ' into ' + ctx.parent + ': ' + msg, 'danger');
        this.listHook('onSuppCheck', { error: msg }, ctx.key, !!ctx.list);
        return;
      }
      this.storeSuppCheck(ctx.key, { error: msg });
    } else {
      var d = suppNormalize(data);
      delete d.id;
      delete d.ns;
      if (ctx.mode === 'peek') {
        this.widenSuppClashes(d, ctx.parent, ctx.key, true);
        this.listHook('onSuppCheck', d, ctx.key, !!ctx.list);
        return;
      }
      if (ctx.mode === 'add') {
        this.widenSuppClashes(d, ctx.parent, ctx.key, true);
        // stored first: adding the step renders the pipeline, which reads it
        this.storeSuppCheck(ctx.key, d);
        this.reportFocus = { kind: 'supp', id: ctx.key };
        this.announceSupp(ctx, d);
        this.pipeline.add(P.suppStep(ctx.parent, ctx.supp, ctx.rdomain, d.plan), 'supp');
        if (d.status === 'error') this.showToast('Merge ' + ctx.supp + ' into ' + ctx.parent + ': ' + this.suppStops(d, ctx.parent), 'warning', null, { silent: !ctx.quiet });
        this.renderJoinCheck();
        this.listHook('onSuppCheck', d, ctx.key, !!ctx.list);
        return;
      }
      var step = this.pipeline.steps.filter(function (s) { return s.key === ctx.key; })[0];
      if (!step) return;
      this.widenSuppClashes(d, ctx.parent, ctx.key, false);
      this.storeSuppCheck(ctx.key, d);
    }
    this.announceSupp(ctx, this.suppChecks[ctx.key]);
    // a quiet check answered synchronously is drawn by the render that asked; a reply from R comes
    // later and is drawn now (the stored check stops the render from asking again)
    if (ctx.quiet && this._suppSync) return;
    this.renderPipeline();
    this.renderJoinCheck();
    this.listHook('onSuppCheck', this.suppChecks[ctx.key], ctx.key, !!ctx.list);
  };

  SideviewEngine.prototype.announceSupp = function (ctx, chk) {
    // the list view speaks for its own checks
    if (!chk || ctx.quiet || ctx.list) return;
    try {
      this.announce(global.SideviewPipeline.saySupp(chk, ctx.parent, ctx.supp)[0], { assertive: !!chk.error });
    } catch (e) { /* silent */ }
  };

  /** The stored check of a supp step; asks for one (with the step's plan) when there is none. */
  SideviewEngine.prototype.suppCheckFor = function (s) {
    var key = s.key || suppKeyOf(s.table, s.supp);
    if (this.suppChecks[key]) return this.suppChecks[key];
    if (this.suppReq[key] || s.enabled === false) return null;
    if (!this.cardElByName(s.table) || !this.cardElByName(s.supp)) return null;
    this.requestSuppCheck(s.table, s.supp, s, { mode: 'check', rdomain: s.rdomain, quiet: true });
    return this.suppChecks[key] || null;
  };

  /** Why a merge would stop: repeats, clashes, two-level QNAMs. */
  SideviewEngine.prototype.suppStops = function (d, table) {
    var parts = [];
    if (d.repeats && d.repeats.n > 0) {
      var qs = [];
      d.repeats.samples.forEach(function (r) { if (r && r.QNAM && qs.indexOf(String(r.QNAM)) < 0) qs.push(String(r.QNAM)); });
      parts.push((qs.length ? qs.join(', ') : 'a QNAM') + (qs.length > 1 ? ' repeat' : ' repeats') + ' for ' +
        suppCount(d.repeats.n, 'record', 'records'));
    }
    if (d.clashes.length) parts.push(d.clashes.join(', ') + ' already in ' + table);
    if (d.two_level.length) parts.push(d.two_level.join(', ') + ' on two IDVAR levels');
    return parts.length ? parts.join('; ') : 'the merge check failed';
  };

  // {text, status, drift, title} for the step line.
  SideviewEngine.prototype.suppDiagState = function (s) {
    var d = this.suppCheckFor(s);
    if (!d) return { text: 'Checking the merge…', status: 'pending' };
    if (d.error) return { text: 'Merge check unavailable', status: 'pending', title: d.error };
    if (d.drift && d.drift.stale) return { text: 'Merge needs refreshing', status: 'warn', drift: true };
    if (d.status === 'error') return { text: 'stops: ' + this.suppStops(d, s.table), status: 'error' };
    var fmt = global.SideviewPipeline.fmtN;
    var t = fmt(d.n_matched) + ' of ' + fmt(d.n_supp) + ' SUPP rows matched';
    if (d.n_orphan > 0) t += ' · ' + suppCount(d.n_orphan, 'orphan SUPP row', 'orphan SUPP rows');
    if (d.bad_idvarval.n > 0) t += ' · ' + suppCount(d.bad_idvarval.n, 'bad IDVARVAL', 'bad IDVARVALs');
    if (d.status === 'warning' && !(d.n_orphan > 0) && !(d.bad_idvarval.n > 0) && d.n_other_rdomain > 0) {
      t += ' · ' + suppCount(d.n_other_rdomain, 'other-RDOMAIN row', 'other-RDOMAIN rows');
    }
    // the pharmaverse style says what the code does; the step's one decision is combineSuppFor()
    if (this.pipeline.style === 'pharmaverse') {
      var cf = this.pipeline.combineSuppFor(s);
      if (cf.ok) {
        // orphans and bad IDVARVALs make combine_supp() warn
        if (d.n_orphan > 0 || d.bad_idvarval.n > 0) t += ' (combine_supp() warns)';
        t += d.combine_supp && d.combine_supp.installed === false ? ' · needs metatools 0.3.0 or later to run' :
          ' · combine_supp()';
      } else if (cf.reason) {
        t += ' · dplyr: ' + cf.reason;
      }
    }
    return { text: t, status: d.status === 'warning' ? 'warn' : 'ok' };
  };

  /** The §4.5 step line: `merge SUPPAE (3 QNAMs on AESEQ) · 14 of 14 SUPP rows matched`. */
  SideviewEngine.prototype.suppLineText = function (s) {
    return this.pipeline.describe(s) + ' · ' + this.suppDiagState(s).text;
  };

  SideviewEngine.prototype.suppDiagLine = function (s) {
    if (s.enabled === false && !this.suppChecks[s.key]) return '';
    var st = this.suppDiagState(s);
    if (st.status === 'pending') {
      return '<button type="button" class="sideview-step-diag is-pending" data-step-action="supp-diag" title="' +
        escapeHtml(st.title || 'Show the merge check') + '"><span>' +
        escapeHtml(st.text) + '</span></button>';
    }
    var html = '<button type="button" class="sideview-step-diag is-' + st.status + '" data-step-action="supp-diag"' +
      ' title="Show the merge check">' + icon(st.status === 'ok' ? 'check' : 'alert') +
      '<span>' + escapeHtml(st.text) + '</span></button>';
    if (st.drift) {
      html += '<button type="button" class="sideview-step-refresh" data-step-action="supp-refresh"' +
        ' title="Plan the merge again from the data">Refresh</button>';
    }
    return html;
  };

  /** Open the merge check at the top of the Discrepancy tab, and check again (with the plan). */
  SideviewEngine.prototype.showSuppCheck = function (stepId) {
    var s = this.pipeline.find(stepId);
    if (!s || s.kind !== 'supp') return;
    this.reportFocus = { kind: 'supp', id: s.key };
    this.activateDrawerTab('discrepancy');
    // the old result stays on screen until the new one comes
    if (!this.suppReq[s.key] && s.enabled !== false) {
      this.requestSuppCheck(s.table, s.supp, s, { mode: 'check', rdomain: s.rdomain });
    }
    this.renderJoinCheck();
  };

  /** Refresh: replace the step's plan with the one the last check found (one undo step). */
  SideviewEngine.prototype.refreshSuppStep = function (stepId) {
    var s = this.pipeline.find(stepId);
    if (!s || s.kind !== 'supp') return false;
    var d = this.suppChecks[s.key];
    if (!d || d.error || !d.plan) return false;
    var next = global.SideviewPipeline.suppStep(s.table, s.supp, s.rdomain, d.plan);
    d.drift = { stale: false, reasons: [] };
    this.syncSuppCombine(s.key);
    this.reportFocus = { kind: 'supp', id: s.key };
    this.pipeline.update(s.id, { keys: next.keys, idvars: next.idvars, qnams: next.qnams, rdomain_col: next.rdomain_col });
    this.renderJoinCheck();
    return true;
  };

  /** Drop the merge checks (and pending replies) of steps that read this card (`null`: all of them). */
  SideviewEngine.prototype.forgetSuppChecks = function (name) {
    var self = this;
    var touches = function (key) {
      if (name === null || name === undefined) return true;
      try { var k = JSON.parse(key); return k[1] === name || k[2] === name; } catch (e) { return false; }
    };
    var dropped = Object.keys(this.suppChecks).filter(touches);
    dropped.forEach(function (k) { delete self.suppChecks[k]; });
    Object.keys(this.suppReq).forEach(function (k) { if (touches(k)) delete self.suppReq[k]; });
    // a reply to a forgotten request is dropped (its id is no longer pending)
    Object.keys(this.suppPending).forEach(function (id) {
      if (touches(self.suppPending[id].key)) delete self.suppPending[id];
    });
    // last: telling the pipeline renders it, and the render may ask for a new check
    dropped.forEach(function (k) { self.pipeline.setSuppCheck(k, null); });
  };

  // A join step the engine has not seen before takes the top of the Discrepancy tab.
  SideviewEngine.prototype.noteNewJoins = function () {
    var self = this;
    this.pipeline.steps.forEach(function (s) {
      if (s.kind !== 'join' || self._seenJoins[s.id]) return;
      self._seenJoins[s.id] = true;
      self.reportFocus = { kind: 'join', id: s.id };
    });
  };

  /**
   * The panel's combine_supp(): yes / combine_supp(): no, <reason> line, in both styles: whether
   * the pharmaverse style would write combine_supp() for this merge (the check's field, then rule 6).
   * Not part of saySupp(), which is the twin of R's sv_say_supp().
   */
  SideviewEngine.prototype.combineSuppLine = function (s, d) {
    var f = combineSuppOf(d);
    if (!f) return '';
    var ok = f.ok === true, reason = f.reason === undefined || f.reason === null ? '' : String(f.reason);
    if (ok) {
      var ap = this.pipeline.combineSuppApplies(s);
      if (!ap.ok) { ok = false; reason = ap.reason; }
    }
    return '<p class="sideview-suppcheck-combine">' +
      escapeHtml('combine_supp(): ' + (ok ? 'yes' : 'no' + (reason ? ', ' + reason : ''))) + '</p>';
  };

  /** The merge check report (design §4.5) in the Discrepancy tab's top box. */
  SideviewEngine.prototype.renderSuppCheck = function (box, s) {
    var esc = escapeHtml;
    var fmt = global.SideviewPipeline.fmtN;
    var d = this.suppCheckFor(s);
    var title = 'Merge check: ' + String(s.supp).toUpperCase() + ' into ' + s.table;
    box.className = 'sideview-joincheck sideview-suppcheck';
    box.setAttribute('data-report', 'supp');
    if (!d) {
      box.innerHTML = '<p class="sideview-joincheck-title sideview-suppcheck-title">' + esc('Checking the merge of ' + s.supp + ' into ' + s.table + '…') + '</p>';
      return;
    }
    if (d.error) {
      box.innerHTML = '<p class="sideview-joincheck-title sideview-suppcheck-title">Merge check unavailable</p><p class="sideview-suppcheck-error">' + esc(d.error) + '</p>';
      return;
    }
    box.classList.add('is-' + (d.status === 'warning' ? 'warn' : d.status));
    var preview = rowsBasis(this.cardElByName(s.table)) === 'preview' || rowsBasis(this.cardElByName(s.supp)) === 'preview';
    var sample = function (r) {
      var v = function (x) { return x === null || x === undefined ? 'NA' : global.SideviewPipeline.numText(x); };
      return [v(r.USUBJID), r.IDVAR === '' ? '(subject)' : v(r.IDVAR), v(r.IDVARVAL), v(r.QNAM)].join(' ');
    };
    var samples = function (head, list) {
      return list.length ? '<p class="sideview-suppcheck-subtitle">' + esc(head) + '</p><ul class="sideview-suppcheck-samples">' +
        list.map(function (r) { return '<li><code>' + esc(sample(r || {})) + '</code></li>'; }).join('') + '</ul>' : '';
    };
    var problems = [];
    if (d.repeats.n > 0) {
      var qs = [];
      d.repeats.samples.forEach(function (r) { if (r && r.QNAM && qs.indexOf(String(r.QNAM)) < 0) qs.push(String(r.QNAM)); });
      problems.push((qs.length ? qs.join(', ') : 'A QNAM') + (qs.length > 1 ? ' repeat' : ' repeats') + ' for ' +
        suppCount(d.repeats.n, 'record', 'records') + ': the code would stop');
    }
    if (d.clashes.length) problems.push(d.clashes.join(', ') + ' already in ' + s.table + ': the code would stop');
    if (d.two_level.length) problems.push(d.two_level.join(', ') + ' on two IDVAR levels: the code would stop');
    if (d.bad_idvarval.n > 0) {
      problems.push(suppCount(d.bad_idvarval.n, 'IDVARVAL value does not', 'IDVARVAL values do not') +
        ' convert to the key type: dropped');
    }
    var keyCols = [];
    d.plan.keys.concat(d.plan.idvars.map(function (v) { return v && v.idvar; })).forEach(function (c) {
      if (c && keyCols.indexOf(String(c)) < 0) keyCols.push(String(c));
    });
    var newCols = d.columns.map(function (c) { return String(c && c.name); });
    var shown = keyCols.concat(newCols.filter(function (c) { return keyCols.indexOf(c) < 0; }));
    var cell = function (v) {
      return v === null || v === undefined ? '<td class="is-na">NA</td>' : '<td>' + esc(cellDisplay(v)) + '</td>';
    };
    var html = [
      '<p class="sideview-joincheck-title sideview-suppcheck-title">' + esc(title) + '</p>',
      preview ? '<p class="sideview-basis-note sideview-suppcheck-basis">Preview rows</p>' : '',
      d.drift.stale ? '<div class="sideview-suppcheck-drift"><span>Merge needs refreshing</span>' +
        '<ul>' + d.drift.reasons.map(function (r) { return '<li>' + esc(r) + '</li>'; }).join('') + '</ul>' +
        '<button type="button" class="sideview-suppcheck-refresh" data-supp-refresh="' + esc(s.id) + '">Refresh</button></div>' : '',
      problems.length ? '<ul class="sideview-joincheck-list sideview-suppcheck-problems">' +
        problems.map(function (t) { return '<li>' + esc(t) + '</li>'; }).join('') + '</ul>' : '',
      this.combineSuppLine(s, d),
      '<dl class="sideview-joincheck-stats sideview-suppcheck-stats">',
      '<dt>' + esc(s.table + ' rows') + '</dt><dd>' + esc(fmt(d.n_parent)) + '</dd>',
      '<dt>SUPP rows</dt><dd>' + esc(fmt(d.n_supp)) + '</dd>',
      '<dt>Matched</dt><dd>' + esc(fmt(d.n_matched)) + '</dd>',
      '<dt>Orphaned</dt><dd>' + esc(fmt(d.n_orphan)) + '</dd>',
      '<dt>Other RDOMAIN rows</dt><dd>' + esc(fmt(d.n_other_rdomain)) + '</dd>',
      '</dl>',
      this.deriveOffersHtml(d.derive_offers),
      samples('Orphaned SUPP rows', d.orphan_samples),
      samples('Repeated SUPP rows', d.repeats.samples),
      samples('IDVARVAL values that do not convert', d.bad_idvarval.samples),
      d.columns.length ? '<p class="sideview-suppcheck-subtitle">New columns</p><ul class="sideview-suppcheck-columns">' +
        d.columns.map(function (c) {
          var lab = c && c.label !== null && c.label !== undefined ? String(c.label) : '';
          return '<li><code>' + esc(c && c.name) + '</code>' + (lab ? '<span>' + esc(lab) + '</span>' : '') + '</li>';
        }).join('') + '</ul>' : '',
      d.preview.length ? '<p class="sideview-suppcheck-subtitle">' + esc('Preview of ' + s.table + ' after the merge') + '</p>' +
        '<table class="sideview-suppcheck-preview"><thead><tr>' +
        shown.map(function (c) { return '<th scope="col">' + esc(c) + '</th>'; }).join('') + '</tr></thead><tbody>' +
        d.preview.map(function (r) {
          r = r || {};
          return '<tr>' + shown.map(function (c) { return cell(r[c]); }).join('') + '</tr>';
        }).join('') + '</tbody></table>' : ''
    ];
    box.innerHTML = html.join('');
  };

  SideviewEngine.prototype.tableSchemas = function () {
    var out = [];
    this.cards.forEach(function (card) {
      var el = card.element;
      if (!el) return;
      var cols = [];
      var vt = el._virtualTable;
      el.querySelectorAll('thead th[data-col-name]').forEach(function (th) {
        var name = th.dataset.colName;
        var numeric = vt && vt.numericCols.indexOf(vt.sourceColName(name)) >= 0;
        cols.push({ name: name, type: numeric ? 'numeric' : th.dataset.colType || '' });
      });
      out.push({ name: card.name || el.dataset.cardName, columns: cols });
    });
    return out;
  };

  function optionList(values, selected) {
    return values.map(function (v) {
      var val = typeof v === 'object' ? v.value : v;
      var lab = typeof v === 'object' ? v.label : v;
      return '<option value="' + escapeHtml(val) + '"' + (val === selected ? ' selected' : '') + '>' +
        escapeHtml(lab) + '</option>';
    }).join('');
  }

  var FILTER_OPS = [
    { value: 'equals', label: '==' }, { value: 'not_equals', label: '!=' },
    { value: 'gt', label: '>' }, { value: 'gte', label: '>=' },
    { value: 'lt', label: '<' }, { value: 'lte', label: '<=' },
    { value: 'in', label: 'in (a, b, ...)' }, { value: 'contains', label: 'contains' },
    { value: 'is_na', label: 'is missing' }, { value: 'not_na', label: 'is not missing' }
  ];
  var AGG_CHOICES = [
    { value: 'n', label: 'count rows' }, { value: 'n_distinct', label: 'distinct' },
    { value: 'mean', label: 'mean' }, { value: 'median', label: 'median' },
    { value: 'sd', label: 'sd' }, { value: 'min', label: 'min' }, { value: 'max', label: 'max' },
    { value: 'sum', label: 'sum' }
  ];

  // What "is missing" / "is not missing" can count as missing too: the same fields in the header popover
  // and in each condition of the filter builder. `kind` is SideviewPipeline.missingKind(), or 'any' for
  // all fields (show() then hides those the column does not take).
  var MISSING_PLACEHOLDER = { number: '-99, 999', text: 'NA, NULL, Unknown' };

  function missingFieldsHtml(kind, errorId) {
    var check = function (name, label) {
      return '<label class="sideview-filter-check"><input type="checkbox" class="sideview-filter-' + name +
        '" data-field="' + name + '" /> ' + label + '</label>';
    };
    return (kind === 'text' || kind === 'any' ? check('blank', 'Also blank') : '') +
      (kind === 'number' || kind === 'any' ? check('inf', 'Also Inf / -Inf') : '') +
      (kind ? '<label class="sideview-filter-more">Also these values <input type="text" class="sideview-filter-sentinels" ' +
        'data-field="sentinels" placeholder="' + (MISSING_PLACEHOLDER[kind] || '') + '" /></label>' : '') +
      '<div class="sideview-filter-error" id="' + errorId + '" role="alert"></div>';
  }

  /** The fields of missingFieldsHtml() under `root`: show them, read them, say what is wrong with them. */
  function missingFields(root) {
    var blank = root.querySelector('.sideview-filter-blank');
    var inf = root.querySelector('.sideview-filter-inf');
    var sentinels = root.querySelector('.sideview-filter-sentinels');
    var errorLine = root.querySelector('.sideview-filter-error');
    function showError(text) {
      if (errorLine) errorLine.textContent = text;
      if (!sentinels) return;
      if (text) {
        sentinels.setAttribute('aria-invalid', 'true');
        sentinels.setAttribute('aria-describedby', errorLine.id);
      } else {
        sentinels.removeAttribute('aria-invalid');
        sentinels.removeAttribute('aria-describedby');
      }
    }
    return {
      sentinels: sentinels,
      showError: showError,
      /** Only the fields a column of this kind takes; null: none. */
      show: function (kind) {
        if (blank) blank.parentNode.hidden = kind !== 'text';
        if (inf) inf.parentNode.hidden = kind !== 'number';
        if (sentinels) {
          sentinels.parentNode.hidden = !kind;
          if (kind) sentinels.placeholder = MISSING_PLACEHOLDER[kind];
        }
        showError('');
      },
      fill: function (from) {
        if (blank) blank.checked = !!from.blank;
        if (inf) inf.checked = !!from.inf;
        if (sentinels) sentinels.value = from.sentinels || '';
      },
      /** Put what is chosen into `spec`. False, with the reason shown, when the values cannot be read. */
      read: function (spec, kind) {
        var text = kind && sentinels ? sentinels.value.trim() : '';
        var error = global.SideviewPipeline.filterSentinels(text, kind === 'number').error;
        if (error) { showError(error); return false; }
        missingOptions(spec, { blank: kind === 'text' && !!blank && blank.checked,
          inf: kind === 'number' && !!inf && inf.checked, sentinels: text });
        return true;
      }
    };
  }

  // The column's type as tableSchemas() gives it: "numeric" for every class R filters as a number.
  function schemaType(schema, col) {
    var c = schema ? schema.columns.filter(function (x) { return x.name === col; })[0] : null;
    return c ? c.type : '';
  }

  /** A condition of the filter builder shows the fields its operator and column take. */
  SideviewEngine.prototype.refreshFilterRow = function (row) {
    var builder = row.closest('.sideview-builder');
    var box = row.querySelector('.sideview-builder-missing');
    if (!builder || !box) return;
    var table = fieldValue(builder, 'table');
    var schema = this.tableSchemas().filter(function (t) { return t.name === table; })[0];
    var col = fieldValue(row, 'col');
    var unary = isUnaryOp(fieldValue(row, 'op'));
    var kind = unary ? global.SideviewPipeline.missingKind(schemaType(schema, col)) : null;
    row.querySelector('[data-field="val"]').hidden = unary;
    box.hidden = !kind;
    box.setAttribute('aria-label', 'Also missing in ' + col);
    missingFields(box).show(kind);
  };

  SideviewEngine.prototype.builderRow = function (kind, cols) {
    var names = cols.map(function (c) { return c.name; });
    var remove = '<button type="button" class="sideview-icon-btn" data-builder-action="remove-row" aria-label="Remove row">' +
      icon('close') + '</button>';
    if (kind === 'filter') {
      return '<div class="sideview-builder-row">' +
        '<select data-field="col" aria-label="Column">' + optionList(names) + '</select>' +
        '<select data-field="op" aria-label="Operator">' + optionList(FILTER_OPS) + '</select>' +
        '<input type="text" data-field="val" placeholder="value" aria-label="Value" />' + remove +
        '<div class="sideview-builder-missing" role="group" hidden>' +
        missingFieldsHtml('any', 'sv-filter-error-' + (++filterErrorCount)) + '</div></div>';
    }
    if (kind === 'arrange') {
      return '<div class="sideview-builder-row">' +
        '<select data-field="col" aria-label="Column">' + optionList(names) + '</select>' +
        '<select data-field="dir" aria-label="Direction">' +
        optionList([{ value: 'asc', label: 'ascending' }, { value: 'desc', label: 'descending' }]) + '</select>' +
        remove + '</div>';
    }
    if (kind === 'summarise') {
      return '<div class="sideview-builder-row">' +
        '<select data-field="fn" aria-label="Summary">' + optionList(AGG_CHOICES) + '</select>' +
        '<select data-field="col" aria-label="Column">' + optionList(names) + '</select>' +
        '<input type="text" data-field="name" placeholder="name (optional)" aria-label="Result name" />' +
        remove + '</div>';
    }
    return '';
  };

  // ---- column inspector ------------------------------------------------------
  // The Inspect tab profiles one column. The gadget asks R, which has the full
  // data (input `column_profile_request` -> message `sideview_column_profile`);
  // the htmlwidget computes it in the browser with SideviewPipeline.columnProfile().

  SideviewEngine.prototype.inspectColumn = function (table, column) {
    this.inspectTarget = { table: table, column: column };
    var drawer = this.container.querySelector('.sideview-drawer');
    if (drawer) drawer.classList.remove('collapsed');
    this.activateDrawerTab('inspect');
  };

  /** Send an input that only the gadget's R session handles; warn (never claim success) without one. */
  SideviewEngine.prototype.sendToR = function (name, value, label) {
    if (this.isGadget() && this.send(name, value)) return true;
    this.showToast(label + ' needs the R session (run sideview() from R). Use Copy instead.', 'warning');
    return false;
  };

  SideviewEngine.prototype.isGadget = function () {
    return this.options.mode !== 'embedded' && typeof global.Shiny !== 'undefined';
  };

  SideviewEngine.prototype.columnProfileFor = function (table, column) {
    var sig = JSON.stringify([table, column]);
    if (this.colProfiles[sig]) return this.colProfiles[sig];
    if (this.colProfilePending[sig]) return null;
    if (this.hasR()) {
      this.colProfilePending[sig] = true;
      // R's card keeps the names it came with: a renamed column is asked for by its source name
      var el = this.cardElByName(table);
      var vt = el && el._virtualTable;
      this.requestColumnProfile({ id: sig, table: table, column: vt ? vt.sourceColName(column) : column }, 0);
      return null;
    }
    var x = this.cardColumns(table, [column], true);
    var p = x.error ? { error: x.error } :
      global.SideviewPipeline.columnProfile(x.cols[column], x.types[column], { label: this.columnLabel(table, column) });
    this.colProfiles[sig] = p;
    return p;
  };

  // Profiles are kept by the name a column has on the canvas: after a rename another column may carry it.
  SideviewEngine.prototype.forgetColumnProfiles = function (table) {
    var caches = [this.colProfiles, this.colProfilePending];
    caches.forEach(function (cache) {
      Object.keys(cache).forEach(function (sig) {
        if (JSON.parse(sig)[0] === table) delete cache[sig];
      });
    });
  };

  SideviewEngine.prototype.requestColumnProfile = function (req, attempt) {
    var self = this;
    if (self.send('column_profile_request', req)) return;
    if (attempt >= 40 || !this.container.isConnected) {
      delete this.colProfilePending[req.id];
      this.colProfiles[req.id] = { error: 'The R session did not answer.' };
      this.renderInspector();
      this.listHook('onColumnProfile', { id: req.id, error: 'The R session did not answer.' });
      return;
    }
    setTimeout(function () { self.requestColumnProfile(req, attempt + 1); }, 250);
  };

  SideviewEngine.prototype.onColumnProfile = function (data) {
    if (!data || !data.id) return;
    delete this.colProfilePending[data.id];
    data.top = asArray(data.top);
    data.issues = asArray(data.issues);
    if (data.histogram) {
      data.histogram.counts = asArray(data.histogram.counts);
      data.histogram.breaks = asArray(data.histogram.breaks);
    }
    this.colProfiles[data.id] = data;
    var t = this.inspectTarget;
    // spoken only for the column now being inspected, never for a stray or earlier reply
    if (t && !data.error && JSON.stringify([t.table, t.column]) === data.id) {
      try {
        this.announce(global.SideviewPipeline.sayProfile(data, t.column)[0]);
      } catch (e) { /* silent */ }
    }
    if (t && JSON.stringify([t.table, t.column]) === data.id) this.renderInspector();
    this.listHook('onColumnProfile', data);
  };

  // ---- validation rules -------------------------------------------------------
  // A rule is {table, column | columns, kind, left?, right?, set?}: range, in_set, not_null or distinct.
  // The engine keeps them, saves them in the workspace state (`rules`) and counts the rows each fails:
  // the gadget and a module ask R (input `rule_check_request` -> message `sideview_rule_check`), the
  // widget computes it with SideviewPipeline.ruleCheck().

  function ruleColumnsOf(rule) {
    if (Array.isArray(rule.columns)) return rule.columns.map(String);
    return rule.column === undefined || rule.column === null ? [] : [String(rule.column)];
  }

  // The stored form: only the fields the kind uses; a missing range bound is null, a set is an array.
  function normalizeRule(rule) {
    if (!rule || typeof rule !== 'object' || typeof rule.table !== 'string') return null;
    if (['range', 'in_set', 'not_null', 'distinct'].indexOf(rule.kind) < 0) return null;
    var cols = ruleColumnsOf(rule);
    if (!cols.length) return null;
    var out = { table: rule.table };
    if (Array.isArray(rule.columns) && rule.columns.length !== 1) out.columns = cols; else out.column = cols[0];
    out.kind = rule.kind;
    if (rule.kind === 'range') {
      out.left = rule.left === undefined ? null : rule.left;
      out.right = rule.right === undefined ? null : rule.right;
    } else if (rule.kind === 'in_set') {
      out.set = asArray(rule.set).slice();
    }
    return out;
  }

  function ruleKey(rule) {
    return JSON.stringify([rule.table, ruleColumnsOf(rule), rule.kind]);
  }

  // Every add, remove or new count redraws the places that show rules, the Validation rules view too.
  SideviewEngine.prototype.renderRules = function () {
    this.renderInspector();
    this.listHook('onRulesChanged', this.rules);
    this.renderPointblank();
  };

  /** Keep a rule; one with the same table, column(s) and kind is replaced. Returns the stored rule or null. */
  SideviewEngine.prototype.addRule = function (rule) {
    var r = normalizeRule(rule);
    if (!r) return null;
    var key = ruleKey(r);
    var at = -1;
    this.rules.forEach(function (x, i) { if (ruleKey(x) === key) at = i; });
    if (at >= 0) this.rules[at] = r; else this.rules.push(r);
    this.renderRules();
    this.scheduleSnapshot();
    return r;
  };

  /** Drop the rule of this table, column and kind (a one-column rule; `column` may be an array for a key). */
  SideviewEngine.prototype.removeRule = function (table, column, kind) {
    var key = JSON.stringify([table, Array.isArray(column) ? column.map(String) : [String(column)], kind]);
    var n = this.rules.length;
    this.rules = this.rules.filter(function (x) { return ruleKey(x) !== key; });
    if (this.rules.length === n) return false;
    this.renderRules();
    this.scheduleSnapshot();
    return true;
  };

  /** The rules of a table; with a column, those that name it. */
  SideviewEngine.prototype.rulesFor = function (table, column) {
    return this.rules.filter(function (r) {
      if (r.table !== table) return false;
      return column === undefined || column === null || ruleColumnsOf(r).indexOf(String(column)) >= 0;
    });
  };

  /**
   * The count for one rule: {n, n_fail, seen?} or {error}; null while R has not answered. Cached by
   * ruleId(). opts.seen also asks for the values seen (up to 50) and asks again if the cached reply
   * was made without it.
   */
  SideviewEngine.prototype.ruleCheckFor = function (table, columns, rule, opts) {
    opts = opts || {};
    columns = asArray(columns).map(String);
    var id = global.SideviewPipeline.ruleId(table, columns, rule);
    var hit = this.ruleChecks[id];
    if (hit && (!opts.seen || hit.error || hit._seenAsked)) return hit;
    // a request is on its way; one made without `seen` does not answer a request for the values seen
    var pend = this.rulePending[id];
    if (pend && (pend.seen || !opts.seen)) return hit || null;
    var spec = { kind: rule.kind, left: rule.left === undefined ? null : rule.left,
      right: rule.right === undefined ? null : rule.right, set: asArray(rule.set) };
    if (this.hasR()) {
      pend = this.rulePending[id] = pend || { n: 0, seen: false };
      pend.n++;
      if (opts.seen) pend.seen = true;
      var req = { id: id, table: table, columns: columns, rule: spec };
      if (opts.seen) req.seen = true;
      this.requestRuleCheck(req, 0);
      return hit || null;
    }
    var out;
    if (rowsBasis(this.cardElByName(table)) === 'preview') {
      out = { error: 'not checked: preview only' };
    } else {
      var x = this.cardColumns(table, columns, true);
      if (x.error) {
        // a table that is not on the canvas (yet) is not remembered: it may be there the next time
        return { error: x.error };
      } else {
        try {
          var r = global.SideviewPipeline.ruleCheck(columns.map(function (c) { return x.cols[c]; }), spec,
            { type: x.types[columns[0]], seen: !!opts.seen });
          out = { n: r.n, n_fail: r.n_fail };
          if (r.seen) out.seen = r.seen;
          out._seenAsked = !!opts.seen;
        } catch (e) {
          out = { error: String(e && e.message || e) };
        }
      }
    }
    this.ruleChecks[id] = out;
    return out;
  };

  SideviewEngine.prototype.requestRuleCheck = function (req, attempt) {
    var self = this;
    if (self.send('rule_check_request', req)) return;
    if (attempt >= 40 || !this.container.isConnected) {
      delete this.rulePending[req.id];
      // kept until resetDataCaches(): forgetting it would ask again on every redraw
      this.ruleChecks[req.id] = { error: 'The R session did not answer.' };
      this.renderRules();
      return;
    }
    setTimeout(function () { self.requestRuleCheck(req, attempt + 1); }, 250);
  };

  SideviewEngine.prototype.onRuleCheck = function (data) {
    if (!data || !data.id) return;
    // a reply nobody waits for (a cache reset, a forged id) is not remembered
    var pend = this.rulePending[data.id];
    if (!pend) return;
    if (--pend.n <= 0) delete this.rulePending[data.id];
    var out = data.error ? { error: String(data.error) } : { n: data.n, n_fail: data.n_fail };
    if (!data.error && data.seen !== undefined && data.seen !== null) out.seen = asArray(data.seen);
    // R echoes whether this reply was made to give the values: asking again would not change it
    if (data.seen_asked && !out.error) out._seenAsked = true;
    this.ruleChecks[data.id] = out;
    this.renderRules();
    // the snapshot carries the counts the pointblank code marks (a failing rule is flagged there)
    this.scheduleSnapshot();
  };

  // ---- the Rules block (Inspect tab and list view) ---------------------------------------
  // Under a column's profile: its one-column rules, each with its text, the rows it fails now, Edit
  // and Remove, then "+ <kind>" buttons for the kinds the column offers and does not have yet. The
  // block is built with DOM calls (table text only as textContent) and listens on its own element, so
  // a redraw drops its listeners with it. One form is open at a time (`this.ruleForm`); its values are
  // kept as they are typed, so a redraw (a count arriving) puts them back, and the focus with them.

  var RULE_ORDER = ['range', 'in_set', 'not_null', 'distinct'];
  var RULE_ADD_TEXT = { range: '+ Range', in_set: '+ Allowed values', not_null: '+ No missing values', distinct: '+ Unique' };
  var RULE_ADD_LABEL = { range: 'a range rule', in_set: 'an allowed values rule', not_null: 'a no missing values rule',
    distinct: 'a unique rule' };
  var RULE_SET_MAX = 50, RULE_VALUE_MAX = 100;

  function ruleValueText(v) {
    if (v === '') return '(empty string)';
    return String(v);
  }

  /** The words for a rule: `between 0 and 150`, `at least 0`, `one of: M, F`, `no missing values`, `unique`. */
  function ruleText(rule) {
    if (rule.kind === 'range') {
      var lo = rule.left, hi = rule.right;
      if (lo !== null && lo !== undefined && hi !== null && hi !== undefined) return 'between ' + lo + ' and ' + hi;
      if (lo !== null && lo !== undefined) return 'at least ' + lo;
      return 'at most ' + hi;
    }
    if (rule.kind === 'in_set') {
      var set = asArray(rule.set);
      return set.length ? 'one of: ' + set.map(ruleValueText).join(', ') : 'one of: (no values)';
    }
    return rule.kind === 'not_null' ? 'no missing values' : 'unique';
  }

  function ruleCountText(res) {
    if (!res) return 'checking...';
    if (res.error) return String(res.error);
    var n = Number(res.n_fail);
    return 'fails now: ' + n.toLocaleString('en-US') + (n === 1 ? ' row' : ' rows');
  }

  /** The kinds a column offers: a range for a number or a date, allowed values up to 50 distinct values. */
  function ruleKindsOffered(p) {
    var out = [];
    if (p.kind === 'numeric' || p.kind === 'date') out.push('range');
    if (Number(p.n_distinct) <= RULE_SET_MAX) out.push('in_set');
    out.push('not_null', 'distinct');
    return out;
  }

  // A typed bound: null when empty, a number (numeric) or a YYYY-MM-DD string (date); undefined if neither.
  function ruleBound(text, isDate) {
    var s = String(text == null ? '' : text).trim();
    if (s === '') return null;
    if (isDate) {
      if (!/^\d{4}-\d{2}-\d{2}$/.test(s)) return undefined;
      var d = new Date(s + 'T00:00:00Z');
      return isNaN(d.getTime()) || d.toISOString().slice(0, 10) !== s ? undefined : s;
    }
    if (!/^[-+]?(\d+\.?\d*|\.\d+)([eE][-+]?\d+)?$/.test(s)) return undefined;
    var n = Number(s);
    return isFinite(n) ? n : undefined;
  }

  // The element (and caret) that has the focus inside `root`, when it is a part of a Rules block.
  SideviewEngine.prototype.rulesFocusOf = function (root) {
    var a = root && root.ownerDocument ? root.ownerDocument.activeElement : null;
    if (!a || !root.contains(a) || !a.getAttribute) return null;
    var key = a.getAttribute('data-rules-focus');
    if (!key) return null;
    var keep = { keys: [key] };
    if (typeof a.selectionStart === 'number') { keep.start = a.selectionStart; keep.end = a.selectionEnd; }
    return keep;
  };

  /** Fill `host` (emptied first) with the Rules block of one column; `where` is 'inspect' or 'list'. */
  SideviewEngine.prototype.fillRulesHost = function (host, table, column, p, where) {
    var keep = this.rulesFocusOf(host);
    while (host.firstChild) host.removeChild(host.firstChild);
    var box = this.rulesBlockEl(table, column, p, where);
    host.appendChild(box);
    this.rulesAttached(box, keep, where);
  };

  // After the block is on the page: give the focus back and speak the counts that arrived.
  SideviewEngine.prototype.rulesAttached = function (box, keep, where) {
    var f = this._rulesFocus;
    var want = f && f.where === where && f.table === box._svTable && f.column === box._svColumn ? f : keep;
    if (want) {
      for (var i = 0; i < want.keys.length; i++) {
        var el = box.querySelector('[data-rules-focus="' + cssEscape(want.keys[i]) + '"]');
        if (!el) continue;
        if (want === this._rulesFocus) this._rulesFocus = null;
        el.focus();
        if (i === 0 && typeof want.start === 'number' && el.setSelectionRange) {
          try { el.setSelectionRange(want.start, want.end); } catch (e) { /* not a text field */ }
        }
        break;
      }
    }
    var say = box._svSay || [];
    if (!say.length || !box.getClientRects().length) return;
    var self = this;
    say.forEach(function (s) {
      if (!self._rulesWaiting[s.id]) return;
      delete self._rulesWaiting[s.id];
      self.announce(s.text, { coalesce: 'rule:' + s.id });
    });
  };

  SideviewEngine.prototype.rulesBlockEl = function (table, column, p, where) {
    var self = this;
    var doc = this.container.ownerDocument || document;
    function mk(tag, cls, text) {
      var e = doc.createElement(tag);
      if (cls) e.className = cls;
      if (text !== undefined && text !== null) e.textContent = String(text);
      return e;
    }
    function btn(text, key, label, cls) {
      var b = mk('button', 'sideview-btn' + (cls ? ' ' + cls : ''), text);
      b.type = 'button';
      b.setAttribute('data-rules-focus', key);
      if (label) b.setAttribute('aria-label', label);
      return b;
    }
    var box = mk('div', 'sideview-rules');
    box.setAttribute('data-rules-where', where);
    box._svSay = [];
    box._svTable = table;
    box._svColumn = column;
    var cardEl = this.cardElByName(table);
    if (cardEl && cardEl.dataset && cardEl.dataset.derived === 'true') {
      box.appendChild(mk('p', 'sideview-builder-hint', 'Rules are for the original tables.'));
      return box;
    }
    var head = mk('p', 'sideview-inspect-section sideview-rules-head', 'Rules');
    head.setAttribute('role', 'heading');
    head.setAttribute('aria-level', where === 'list' ? '4' : '3');
    box.appendChild(head);

    var form = this.ruleForm;
    if (form && form.where === where && where === 'inspect' && (form.table !== table || form.column !== column)) {
      // the inspector moved on to another column: its open form is dropped
      form = this.ruleForm = null;
    }
    var mine = form && form.where === where && form.table === table && form.column === column ? form : null;

    var rules = this.rulesFor(table, column).filter(function (r) { return ruleColumnsOf(r).length === 1; });
    rules.sort(function (a, b) { return RULE_ORDER.indexOf(a.kind) - RULE_ORDER.indexOf(b.kind); });
    if (!rules.length) {
      box.appendChild(mk('p', 'sideview-builder-hint sideview-rules-empty', 'No rules yet.'));
    } else {
      var ul = mk('ul', 'sideview-rules-list');
      rules.forEach(function (r) {
        var text = ruleText(r);
        var res = self.ruleCheckFor(table, [column], r);
        var id = global.SideviewPipeline.ruleId(table, [column], r);
        if (!res) self._rulesWaiting[id] = true;
        var count = ruleCountText(res);
        if (res) box._svSay.push({ id: id, text: column + ' ' + text + ': ' + count });
        var li = mk('li', 'sideview-rules-row');
        li.setAttribute('data-rules-kind', r.kind);
        var words = mk('span', 'sideview-rules-words');
        words.appendChild(mk('span', 'sideview-rules-text', text));
        var c = mk('span', 'sideview-rules-count', count);
        if (res && res.error) c.classList.add('sideview-rules-count-error');
        else if (res && Number(res.n_fail) > 0) c.classList.add('sideview-rules-count-fail');
        words.appendChild(c);
        if (r.kind === 'in_set') words.appendChild(mk('span', 'sideview-rules-note', 'missing values fail this rule too'));
        li.appendChild(words);
        var acts = mk('span', 'sideview-rules-actions');
        // a range or a set has values to change; "no missing values" and "unique" have none
        if (r.kind === 'range' || r.kind === 'in_set') {
          acts.appendChild(btn('Edit', 'edit:' + r.kind, 'Edit rule ' + column + ' ' + text));
        }
        acts.appendChild(btn('Remove', 'remove:' + r.kind, 'Remove rule ' + column + ' ' + text));
        li.appendChild(acts);
        ul.appendChild(li);
      });
      box.appendChild(ul);
    }

    if (mine) box.appendChild(this.ruleFormEl(mine, p, mk, btn));

    var have = {};
    rules.forEach(function (r) { have[r.kind] = true; });
    var offered = ruleKindsOffered(p).filter(function (k) { return !have[k]; });
    if (offered.length) {
      var adds = mk('div', 'sideview-rules-add');
      offered.forEach(function (k) {
        adds.appendChild(btn(RULE_ADD_TEXT[k], 'add:' + k, 'Add ' + RULE_ADD_LABEL[k] + ' to ' + column));
      });
      box.appendChild(adds);
    }

    box.addEventListener('click', function (e) {
      var b = e.target && e.target.closest ? e.target.closest('button[data-rules-focus]') : null;
      if (!b || !box.contains(b)) return;
      self.onRulesAction(b.getAttribute('data-rules-focus'), table, column, p, where);
    });
    box.addEventListener('input', function (e) {
      var f = self.ruleForm;
      var key = e.target && e.target.getAttribute ? e.target.getAttribute('data-rules-focus') : null;
      if (!f || !key) return;
      if (key === 'form:left') f.left = e.target.value;
      else if (key === 'form:right') f.right = e.target.value;
      else if (key === 'form:typed') f.typed = e.target.value;
    });
    box.addEventListener('keydown', function (e) {
      if (!e.target || !e.target.closest || !e.target.closest('.sideview-rules-form')) return;
      if (e.key === 'Escape') {
        e.preventDefault();
        e.stopPropagation();
        self.onRulesAction('form:cancel', table, column, p, where);
      } else if (e.key === 'Enter' && !e.ctrlKey && !e.metaKey && !e.altKey && !e.shiftKey &&
                 e.target.tagName === 'INPUT') {
        e.preventDefault();
        e.stopPropagation();
        var typed = e.target.getAttribute('data-rules-focus') === 'form:typed' && String(e.target.value).trim() !== '';
        self.onRulesAction(typed ? 'form:add-value' : 'form:submit', table, column, p, where);
      }
    });
    return box;
  };

  SideviewEngine.prototype.ruleFormEl = function (f, p, mk, btn) {
    var self = this;
    var isDate = p.kind === 'date';
    var wrap = mk('div', 'sideview-rules-form');
    wrap.setAttribute('role', 'group');
    var title = (f.kind === 'range' ? 'Range' : 'Allowed values') + ' for ' + f.column;
    wrap.setAttribute('aria-label', (f.editing ? 'Edit ' : 'Add ') + title);
    wrap.appendChild(mk('p', 'sideview-rules-form-title', (f.editing ? 'Edit: ' : 'Add: ') + title));
    function input(label, key, value) {
      var lab = mk('label', 'sideview-builder-field sideview-rules-field');
      lab.appendChild(doc().createTextNode(label));
      var inp = mk('input');
      inp.type = 'text';
      inp.setAttribute('data-rules-focus', key);
      inp.setAttribute('autocomplete', 'off');
      inp.value = value == null ? '' : String(value);
      lab.appendChild(inp);
      return { lab: lab, inp: inp };
    }
    function doc() { return self.container.ownerDocument || document; }
    if (f.kind === 'range') {
      var row = mk('div', 'sideview-rules-fields');
      var lo = input('From', 'form:left', f.left);
      var hi = input('To', 'form:right', f.right);
      [lo, hi].forEach(function (x) {
        if (isDate) x.inp.placeholder = 'YYYY-MM-DD';
        else x.inp.setAttribute('inputmode', 'decimal');
        row.appendChild(x.lab);
      });
      wrap.appendChild(row);
      wrap.appendChild(mk('p', 'sideview-builder-hint', 'Leave one end empty for an open end.'));
    } else {
      if (f.set === null) {
        var res = this.ruleCheckFor(f.table, [f.column], { kind: 'in_set', set: [] }, { seen: true });
        if (res && res.error) {
          f.set = [];
          f.seenNote = 'The values seen could not be listed: ' + res.error;
        } else if (res && res._seenAsked) {
          f.set = res.seen ? asArray(res.seen).slice() : [];
          // no list after asking for one: the column has more than 50 values
          if (!res.seen) f.seenNote = 'More than ' + RULE_SET_MAX + ' values: type the allowed values.';
        }
      }
      wrap.appendChild(mk('p', 'sideview-builder-hint sideview-rules-note', 'missing values fail this rule too'));
      if (f.set === null) {
        wrap.appendChild(mk('p', 'sideview-builder-hint', 'Listing the values seen...'));
      } else {
        if (f.seenNote) wrap.appendChild(mk('p', 'sideview-builder-hint', f.seenNote));
        var ul = mk('ul', 'sideview-rules-values');
        ul.setAttribute('aria-label', 'Allowed values');
        f.set.forEach(function (v, i) {
          var li = mk('li');
          li.appendChild(mk('span', 'sideview-rules-value', ruleValueText(v)));
          var x = btn('', 'form:drop:' + i, 'Remove ' + ruleValueText(v) + ' from the allowed values', 'sideview-rules-drop');
          x.innerHTML = icon('close');
          ul.appendChild(li);
          li.appendChild(x);
        });
        wrap.appendChild(ul);
        if (!f.set.length) wrap.appendChild(mk('p', 'sideview-builder-hint', 'No values yet.'));
      }
      var add = mk('div', 'sideview-rules-fields');
      var typed = input('Add a value', 'form:typed', f.typed);
      if (p.kind === 'numeric') typed.inp.setAttribute('inputmode', 'decimal');
      add.appendChild(typed.lab);
      add.appendChild(btn('Add value', 'form:add-value', null, 'sideview-rules-add-value'));
      wrap.appendChild(add);
    }
    if (f.error) {
      var err = mk('p', 'sideview-rules-error', f.error);
      wrap.appendChild(err);
    }
    var acts = mk('div', 'sideview-rules-form-actions');
    acts.appendChild(btn(f.editing ? 'Save' : 'Add', 'form:submit', (f.editing ? 'Save ' : 'Add ') + title,
      'sideview-btn-primary'));
    acts.appendChild(btn('Cancel', 'form:cancel', 'Cancel ' + title));
    wrap.appendChild(acts);
    return wrap;
  };

  // Move the typed value into the form's set; returns what is wrong with it, or null.
  SideviewEngine.prototype.ruleTakeTyped = function (f, p) {
    var s = String(f.typed == null ? '' : f.typed).trim();
    if (s === '') return 'Type a value to add.';
    var v = s;
    if (p.kind === 'numeric') {
      v = ruleBound(s, false);
      if (v === undefined || v === null) return 'Type a number: ' + s;
    } else if (s.length > RULE_VALUE_MAX) {
      return 'A value can have at most ' + RULE_VALUE_MAX + ' characters.';
    }
    if (f.set === null || f.set === undefined) return 'The values seen are still being listed.';
    if (f.set.some(function (x) { return String(x) === String(v); })) return ruleValueText(v) + ' is already in the list.';
    if (f.set.length >= RULE_SET_MAX) return 'At most ' + RULE_SET_MAX + ' allowed values.';
    f.set.push(v);
    f.typed = '';
    f.error = null;
    return null;
  };

  SideviewEngine.prototype.onRulesAction = function (key, table, column, p, where) {
    var self = this;
    var parts = key.split(':');
    var kind = parts[1];
    var f = this.ruleForm;
    function focus(keys) { self._rulesFocus = { where: where, table: table, column: column, keys: keys }; }
    function fail(msg) {
      f.error = msg;
      self.announce(msg, { assertive: true });
      self.renderRules();
    }
    function existing(k) {
      return self.rulesFor(table, column).filter(function (r) { return r.kind === k && ruleColumnsOf(r).length === 1; })[0];
    }
    function store(rule) {
      var r = normalizeRule(rule);
      if (!r) return;
      self._rulesWaiting[global.SideviewPipeline.ruleId(table, [column], r)] = true;
      self.ruleForm = null;
      focus(['edit:' + r.kind, 'remove:' + r.kind]);
      self.addRule(r);
    }
    if (parts[0] === 'add') {
      if (kind === 'not_null' || kind === 'distinct') {
        if (f && f.where === where && f.table === table && f.column === column) this.ruleForm = null;
        store({ table: table, column: column, kind: kind });
        return;
      }
      var st = p.stats || {};
      this.ruleForm = { where: where, table: table, column: column, kind: kind, editing: false,
        left: kind === 'range' && st.min !== undefined && st.min !== null ? String(st.min) : '',
        right: kind === 'range' && st.max !== undefined && st.max !== null ? String(st.max) : '',
        set: kind === 'in_set' ? null : undefined, typed: '', error: null, returnKey: key };
      focus([kind === 'range' ? 'form:left' : 'form:typed']);
      this.renderRules();
    } else if (parts[0] === 'edit') {
      var r = existing(kind);
      if (!r) return;
      this.ruleForm = { where: where, table: table, column: column, kind: kind, editing: true,
        left: r.left === null || r.left === undefined ? '' : String(r.left),
        right: r.right === null || r.right === undefined ? '' : String(r.right),
        set: kind === 'in_set' ? asArray(r.set).slice() : undefined, typed: '', error: null, returnKey: key };
      focus([kind === 'range' ? 'form:left' : 'form:typed']);
      this.renderRules();
    } else if (parts[0] === 'remove') {
      if (f && f.where === where && f.table === table && f.column === column && f.kind === kind) this.ruleForm = null;
      focus(['add:' + kind, 'add:range', 'add:in_set', 'add:not_null', 'add:distinct']);
      if (!this.removeRule(table, column, kind)) this.renderRules();
      this.announce('Rule removed.');
    } else if (!f) {
      return;
    } else if (key === 'form:cancel') {
      this.ruleForm = null;
      focus([f.returnKey, 'add:' + f.kind, 'edit:' + f.kind]);
      this.renderRules();
    } else if (parts[0] === 'form' && parts[1] === 'drop') {
      var i = Number(parts[2]);
      if (!f.set || !(i >= 0 && i < f.set.length)) return;
      f.set.splice(i, 1);
      f.error = null;
      focus(['form:drop:' + i, 'form:drop:' + (i - 1), 'form:typed']);
      this.renderRules();
    } else if (key === 'form:add-value') {
      focus(['form:typed']);
      var bad = this.ruleTakeTyped(f, p);
      if (bad) return fail(bad);
      this.announce('Added ' + ruleValueText(f.set[f.set.length - 1]) + '.');
      this.renderRules();
    } else if (key === 'form:submit') {
      if (f.kind === 'range') {
        var isDate = p.kind === 'date';
        var lo = ruleBound(f.left, isDate), hi = ruleBound(f.right, isDate);
        var what = isDate ? 'a date as YYYY-MM-DD' : 'a number';
        if (lo === undefined) { focus(['form:left']); return fail('From must be ' + what + '.'); }
        if (hi === undefined) { focus(['form:right']); return fail('To must be ' + what + '.'); }
        if (lo === null && hi === null) { focus(['form:left']); return fail('Give From, To or both.'); }
        if (lo !== null && hi !== null && lo > hi) { focus(['form:left']); return fail('From must not be above To.'); }
        store({ table: table, column: column, kind: 'range', left: lo, right: hi });
      } else {
        if (f.set === null) { focus(['form:typed']); return fail('The values seen are still being listed.'); }
        // a value left in the box is meant to be in the set
        if (String(f.typed == null ? '' : f.typed).trim() !== '') {
          var msg = this.ruleTakeTyped(f, p);
          if (msg) { focus(['form:typed']); return fail(msg); }
        }
        if (!f.set.length) { focus(['form:typed']); return fail('Keep at least one allowed value.'); }
        store({ table: table, column: column, kind: 'in_set', set: f.set.slice() });
      }
    }
  };

  // Variable label from R (haven/labelled `label` attribute), sent with widget cards.
  SideviewEngine.prototype.columnLabel = function (table, column) {
    var labels = null;
    this.cards.forEach(function (c) { if (c.name === table) labels = c.colLabels; });
    return labels && labels[column] ? String(labels[column]) : null;
  };

  // "<domain> · <dataset label>" under the card picker, for a tagged card.
  SideviewEngine.prototype.inspectorDatasetHtml = function (table) {
    var tag = null;
    this.cards.forEach(function (c) { if (c.name === table) tag = c.cdisc; });
    if (!tag || !tag.domain) return '';
    var text = [tag.domain, tag.label].filter(Boolean).join(' · ');
    return '<p class="sideview-inspect-dataset">' + escapeHtml(text) + '</p>';
  };

  SideviewEngine.prototype.renderInspector = function () {
    var pane = this.container.querySelector('.sideview-drawer-content > [data-pane="inspect"]');
    if (!pane) return;
    var keep = this.rulesFocusOf(pane);
    var schemas = this.tableSchemas().filter(function (t) { return t.columns.length; });
    if (!schemas.length) {
      pane.innerHTML = '<p class="sideview-drawer-desc">Add a table to the canvas to inspect its columns.</p>';
      return;
    }
    var t = this.inspectTarget || {};
    var schema = schemas.filter(function (s) { return s.name === t.table; })[0] || schemas[0];
    var names = schema.columns.map(function (c) { return c.name; });
    var column = names.indexOf(t.column) >= 0 ? t.column : names[0];
    this.inspectTarget = { table: schema.name, column: column };
    var p = this.columnProfileFor(schema.name, column);
    var body;
    if (!p) {
      body = '<p class="sideview-drawer-desc">' + (isFullLazy(this.cardElByName(schema.name)) ?
        'Checking the whole table…' : 'Profiling ' + escapeHtml(column) + '…') + '</p>';
    }
    else if (p.error) body = '<p class="sideview-drawer-desc">' + escapeHtml(p.error) + '</p>';
    else body = this.profileHtml(column, p, schema.name);
    pane.innerHTML = '<div class="sideview-inspector">' +
      '<div class="sideview-inspect-pick">' +
      '<label class="sideview-builder-field">Table <select data-inspect="table">' +
      optionList(schemas.map(function (s) { return s.name; }), schema.name) + '</select></label>' +
      '<label class="sideview-builder-field">Column <select data-inspect="column">' +
      optionList(names, column) + '</select></label></div>' +
      this.inspectorDatasetHtml(schema.name) +
      '<div class="sideview-inspect-body" aria-live="polite">' + body + '</div>' +
      '<div class="sideview-builder-actions">' +
      '<button type="button" class="sideview-btn" data-action="export-codebook" title="One row per column of every table, as CSV">' +
      icon('download') + ' Export codebook</button> ' +
      '<button type="button" class="sideview-btn" data-action="export-report" title="The steps, the code and what each table holds, as a Quarto report">' +
      icon('download') + ' Export report</button></div></div>';
    // the Rules block sits outside the live body: a count arriving is spoken once, by announce()
    if (p && !p.error) {
      var host = pane.querySelector('.sideview-inspect-body');
      var box = this.rulesBlockEl(schema.name, column, p, 'inspect');
      host.parentNode.insertBefore(box, host.nextSibling);
      this.rulesAttached(box, keep, 'inspect');
    }
    var specHtml = this.specBlockHtml(this.specCardIdOf(schema.name), column, 'inspect');
    if (specHtml) {
      var anchor = pane.querySelector('.sideview-rules') || pane.querySelector('.sideview-inspect-body');
      anchor.insertAdjacentHTML('afterend', specHtml);
    }
  };

  function fmtNum(v) {
    if (v === null || v === undefined || v === '') return '–';
    if (typeof v !== 'number') return String(v);
    if (!isFinite(v)) return String(v);
    var a = Math.abs(v);
    if (a !== 0 && (a >= 1e9 || a < 1e-3)) return v.toPrecision(4);
    // Whole numbers in full; otherwise about 4 significant digits, keeping every integer digit
    // and at least one decimal (5.33789 -> 5.338, 0.012345 -> 0.01235, 1234.567 -> 1,234.6).
    if (Number.isInteger(v)) return v.toLocaleString('en-US');
    var dp = Math.min(6, Math.max(1, 3 - Math.floor(Math.log10(a))));
    return v.toLocaleString('en-US', { minimumFractionDigits: 0, maximumFractionDigits: dp });
  }

  SideviewEngine.prototype.profileHtml = function (column, p, table) {
    var esc = escapeHtml;
    var fmt = function (n) { return Number(n).toLocaleString('en-US'); };
    var rows = [
      ['Rows', fmt(p.n)],
      ['Missing', fmt(p.n_missing) + ' (' + (100 * p.pct_missing).toFixed(1) + '%)'],
      ['Distinct', fmt(p.n_distinct)],
      ['Unique key', p.unique_key ? 'Yes' : 'No']
    ];
    var st = p.stats;
    if (st) {
      if (p.kind === 'numeric') {
        rows.push(['Min', fmtNum(st.min)], ['Q1', fmtNum(st.q1)], ['Median', fmtNum(st.median)],
          ['Q3', fmtNum(st.q3)], ['Max', fmtNum(st.max)], ['IQR', fmtNum(st.q3 - st.q1)],
          ['Mean', fmtNum(st.mean)], ['SD', fmtNum(st.sd)]);
      } else {
        rows.push(['Earliest', esc(st.min)], ['Median', esc(st.median)], ['Latest', esc(st.max)]);
      }
    }
    var html = '<div class="sideview-inspect-head"><span class="sideview-inspect-name">' + esc(column) + '</span>' +
      '<span class="sideview-inspect-kind">' + esc(p['class'] || p.kind) + '</span></div>';
    if (p.label) html += '<p class="sideview-inspect-label">' + esc(p.label) + '</p>';
    // profiled fewer rows than the table has (a preview of a larger table)
    if (table) html += basisNoteHtml([{ n: p.n, total: tableRows(this.cardElByName(table)), name: table }]);
    html += '<dl class="sideview-inspect-stats">' + rows.map(function (r) {
      return '<div><dt>' + r[0] + '</dt><dd>' + r[1] + '</dd></div>';
    }).join('') + '</dl>';
    if (p.histogram && p.histogram.counts.length) html += this.histogramSvg(p.histogram);
    if (p.top && p.top.length) {
      var max = Math.max.apply(null, p.top.map(function (t) { return t.n; }));
      html += '<p class="sideview-inspect-section">Most common values</p><ul class="sideview-inspect-top">' +
        p.top.map(function (t) {
          var shown = t.value === '' ? '<em>(empty string)</em>' : esc(t.value);
          var pct = p.n ? (100 * t.n / p.n).toFixed(1) + '%' : '';
          return '<li><span class="sideview-inspect-value">' + shown + '</span>' +
            '<span class="sideview-inspect-track"><span class="sideview-inspect-fill" style="width:' +
            (100 * t.n / max).toFixed(1) + '%"></span></span>' +
            '<span class="sideview-inspect-n">' + fmt(t.n) + ' <span class="sideview-inspect-pct">' + pct + '</span></span></li>';
        }).join('') + '</ul>';
      if (p.n_other > 0) html += '<p class="sideview-builder-hint">and ' + fmt(p.n_other) + ' more distinct values</p>';
    }
    var issues = p.issues || [];
    html += '<p class="sideview-inspect-section">Checks</p>';
    html += issues.length ?
      '<ul class="sideview-inspect-issues">' + issues.map(function (i) {
        return '<li>' + icon('alert') + '<span>' + esc(i) + '</span></li>';
      }).join('') + '</ul>' :
      '<p class="sideview-inspect-ok">' + icon('check') + '<span>No problems found.</span></p>';
    return html;
  };

  SideviewEngine.prototype.histogramSvg = function (h) {
    var W = 300, H = 72, counts = h.counts, n = counts.length;
    var max = Math.max.apply(null, counts) || 1;
    var bw = W / n, bars = '';
    for (var i = 0; i < n; i++) {
      var bh = counts[i] ? Math.max(1, Math.round(H * counts[i] / max)) : 0;
      var lo = h.breaks[i], hi = h.breaks[Math.min(i + 1, h.breaks.length - 1)];
      bars += '<rect class="sideview-inspect-bar" x="' + (i * bw + 0.5).toFixed(2) + '" y="' + (H - bh) +
        '" width="' + Math.max(1, bw - 1).toFixed(2) + '" height="' + bh + '"><title>' +
        escapeHtml(fmtNum(lo) + ' to ' + fmtNum(hi) + ': ' + counts[i]) + '</title></rect>';
    }
    return '<figure class="sideview-inspect-hist">' +
      '<svg viewBox="0 0 ' + W + ' ' + H + '" preserveAspectRatio="none" role="img" aria-label="Histogram of ' +
      n + ' bins">' + bars + '</svg>' +
      '<figcaption><span>' + escapeHtml(fmtNum(h.breaks[0])) + '</span><span>' +
      escapeHtml(fmtNum(h.breaks[h.breaks.length - 1])) + '</span></figcaption></figure>';
  };

  // ---- CDISC tags -----------------------------------------------------------------

  function parseJsonAttr(el, attr) {
    return parseJsonText(el.getAttribute ? el.getAttribute(attr) : null);
  }

  function parseJsonText(raw) {
    if (!raw) return null;
    try { return JSON.parse(raw); } catch (err) { return null; }
  }

  // Every column of a card as it was put on the canvas (a rename in the grid does not change it).
  // A pre-rendered table with no rows has no column list in its grid: its header ports name them.
  function importedColNames(cardEl, vt) {
    if (vt && vt.sourceColNames && vt.sourceColNames.length) return vt.sourceColNames.slice();
    var out = [];
    cardEl.querySelectorAll('.sideview-col-port').forEach(function (port) {
      if (port.dataset && port.dataset.colName !== undefined && out.indexOf(port.dataset.colName) < 0) {
        out.push(port.dataset.colName);
      }
    });
    return out;
  }

  // Tooltip of the domain badge (spec 7): "<label> · <standard> <class>", the evidence lines,
  // then "supplements <parent>". Plain text: it goes into the title property.
  function cdiscTitle(tag) {
    var kind = [tag.standard, tag['class']].filter(Boolean).join(' ');
    var head = [tag.label, kind].filter(Boolean).join(' \u00b7 ');
    var lines = head ? [head] : [];
    var ev = tag.evidence;
    if (typeof ev === 'string') ev = [ev];
    if (Array.isArray(ev)) ev.forEach(function (e) { if (e !== null && e !== undefined && e !== '') lines.push(String(e)); });
    if (tag.parent) lines.push('supplements ' + tag.parent);
    return lines.join('\n');
  }

  /**
   * Create, update or remove the domain badge in a card's title bar (after the name) from
   * cardMeta.cdisc, and keep el.dataset.cdiscDomain in step (removed when untagged).
   * The domain and the title are set as text, never as markup.
   */
  SideviewEngine.prototype.renderCdiscBadge = function (cardMeta) {
    var el = cardMeta && cardMeta.element;
    if (!el) return;
    var tag = cardMeta.cdisc && cardMeta.cdisc.domain ? cardMeta.cdisc : null;
    var old = el.querySelector('.sideview-badge-cdisc');
    this.renderSuppButton(cardMeta);
    if (!tag) {
      if (old) old.remove();
      delete el.dataset.cdiscDomain;
      return;
    }
    var std = String(tag.standard || '').toLowerCase();
    var badge = old;
    if (!badge) {
      badge = document.createElement('span');
      var titleEl = el.querySelector('.sideview-card-header .sideview-card-title');
      var group = titleEl && titleEl.parentNode;
      if (!group) return;
      group.insertBefore(badge, titleEl.nextSibling);
    }
    badge.className = 'sideview-badge sideview-badge-cdisc' + (/^(sdtm|send|adam)$/.test(std) ? ' sv-cdisc-' + std : '');
    badge.textContent = String(tag.domain);
    badge.title = cdiscTitle(tag);
    el.dataset.cdiscDomain = String(tag.domain);
  };

  /** Apply a sideview_cdisc_update: {card_id: tag | null}. An unknown card id is ignored. */
  SideviewEngine.prototype.setCdiscTags = function (tags) {
    if (!tags || typeof tags !== 'object') return;
    var self = this, touched = false;
    Object.keys(tags).forEach(function (id) {
      var meta = self.cards.get(id);
      if (!meta) return;
      meta.cdisc = tags[id] || null;
      self.renderCdiscBadge(meta);
      touched = true;
    });
    if (touched) {
      // a parent's tag decides the other cards' Merge into buttons too
      this.refreshSuppButtons();
      this.renderInspector();
    }
  };

  // ---- spec check (E5) -----------------------------------------------------------
  // R checks every card against the spec and sends the findings (sv_spec_payload()); the browser only
  // shows them: a badge per card, the Spec block of the inspector and the list view.

  function plainObject(x) {
    return x && typeof x === 'object' && !Array.isArray(x) ? x : null;
  }

  function nWord(n, one, many) { return n + ' ' + (n === 1 ? one : many); }

  /** Apply a spec payload {spec, cards, code?, notice?}: redraws every badge, the inspector and the list view. */
  SideviewEngine.prototype.setSpec = function (payload) {
    if (!plainObject(payload)) return;
    var spec = plainObject(payload.spec);
    this.spec = spec && Object.keys(spec).length ? spec : null;
    this.specCards = plainObject(payload.cards) || {};
    this.specCode = typeof payload.code === 'string' ? payload.code : null;
    this.specNotice = payload.notice ? String(payload.notice) : null;
    var self = this;
    this.cards.forEach(function (meta) { self.renderSpecBadge(meta); });
    // an inspector already drawn is redrawn; none is started here (it would ask R for a profile)
    if (this.container.querySelector('[data-pane="inspect"] .sideview-inspector')) this.renderInspector();
    this.listHook('onSpecChanged');
    this.renderSpecCheck();
    if (this.specNotice) this.showToast(this.specNotice, 'warning');
  };

  // ---- the Spec check view (metacore) ---------------------------------------------------
  // The drawer's panel (beside Validation rules) and the list view's section show this.spec's findings
  // per card and, when R wrote it (payload.code: the gadget, or the widget's spec_code = TRUE), the
  // check script. Every spec- and table-derived text is escaped.

  /** The view has something to say: a spec, or the RStudio gadget (which can load one). */
  SideviewEngine.prototype.specToggleShown = function () {
    return !!this.spec || this.specCanLoad();
  };

  /** Load spec... is there: the gadget with R's file dialog (not a module, not a plain sideview_server() app). */
  SideviewEngine.prototype.specCanLoad = function () {
    return this.isGadget() && this.container.getAttribute('data-sv-file-dialog') === 'r';
  };

  /** Open or close the drawer's Spec check view (open: true/false forces it). */
  SideviewEngine.prototype.toggleSpecCheck = function (btn, open) {
    var panel = this.container.querySelector('.sv-spec-panel');
    if (!panel) return;
    this.specOpen = open === undefined ? !this.specOpen : !!open;
    panel.hidden = !this.specOpen;
    btn = btn || this.container.querySelector('.sideview-pipeline-bar [data-action="show-spec-check"]');
    if (btn) btn.setAttribute('aria-expanded', this.specOpen ? 'true' : 'false');
    this.renderSpecCheck();
  };

  // The lines of one checked card: [text, isIssue] pairs; "No issues" only when there is nothing else to say.
  function specFindingLines(f) {
    var out = [];
    var miss = asArray(f.missing), extra = asArray(f.extra);
    if (miss.length) out.push(['Missing: ' + miss.join(', '), true]);
    if (extra.length) out.push(['Extra: ' + extra.join(', '), true]);
    var k = plainObject(f.keys);
    if (!k) {
      out.push(['No keys in the spec', false]);
    } else if (asArray(k.missing).length) {
      out.push(['Keys missing: ' + asArray(k.missing).join(', '), true]);
    } else if (Number(k.n_dup_rows) > 0) {
      out.push([Number(k.n_dup_rows) + ' rows share a key (' + asArray(k.variables).join(', ') + ')', true]);
    }
    asArray(f.ct).forEach(function (ct) {
      if (ct) out.push([String(ct.variable) + ' (codelist ' + String(ct.codelist) + '): ' + specCtBody(ct), true]);
    });
    asArray(f.not_checked).forEach(function (v) { out.push(['Not checked: ' + String(v) + ' (several codelists)', false]); });
    if (!out.length && !(Number(f.n_issues) > 0)) out.push(['No issues', false]);
    return out;
  }

  /** The view as escaped HTML: the spec label (or why there is none), one section per checked card, the script. */
  SideviewEngine.prototype.specCheckHtml = function () {
    var spec = this.spec, self = this;
    var canLoad = this.specCanLoad();
    var h = '<div class="sv-spec-check"><div class="sv-spec-check-top">';
    if (spec) {
      h += '<p class="sv-spec-check-label" tabindex="-1">' + escapeHtml('Spec: ' + (spec.label || 'spec')) + '</p>';
    } else {
      h += '<p class="sv-spec-empty" tabindex="-1">' +
        escapeHtml(canLoad ? 'No spec. Pass spec = to sideview() or use Load spec...' : 'No spec.') + '</p>';
    }
    if (canLoad) {
      h += '<button type="button" class="sideview-btn sv-spec-load" data-action="load-spec">Load spec...</button>';
    }
    h += '</div>';
    if (spec && spec.unavailable) {
      if (this.specNotice) h += '<p class="sv-spec-notice">' + escapeHtml(this.specNotice) + '</p>';
    } else if (spec) {
      var unmatched = [];
      this.cards.forEach(function (meta, id) {
        var f = plainObject(self.specCards[id]);
        if (!f) return;
        if (f.state === 'no_match') { unmatched.push(meta.name); return; }
        var title = f.state ? String(meta.name) : meta.name + ' -> ' + String(f.dataset);
        var lines = f.state ? [['Not checked: ' + String(f.message || f.state), false]] : specFindingLines(f);
        h += '<section class="sv-spec-card" data-spec-card="' + escapeHtml(String(id)) + '">' +
          '<p class="sv-spec-card-head" role="heading" aria-level="3" tabindex="-1">' + escapeHtml(title) + '</p>' +
          '<ul class="sv-spec-lines">' + lines.map(function (l) {
            return '<li' + (l[1] ? ' class="sv-spec-bad"' : '') + '>' + escapeHtml(l[0]) + '</li>';
          }).join('') + '</ul></section>';
      });
      if (unmatched.length) {
        h += '<p class="sv-spec-unmatched" tabindex="-1">' + escapeHtml('No dataset in the spec: ' + unmatched.join(', ')) + '</p>';
      }
      if (typeof this.specCode === 'string') {
        h += '<pre class="sideview-code-block sv-spec-pre"><code class="sv-spec-code">' + escapeHtml(this.specCode) +
          '</code></pre><div class="sv-spec-actions">' +
          '<button type="button" class="sideview-btn" data-action="copy-spec" aria-label="Copy spec check code">Copy</button>' +
          (this.canInsertCode() ? '<button type="button" class="sideview-btn sideview-btn-primary" data-action="insert-spec"' +
            ' aria-label="Insert Script: spec check code">Insert Script</button>' : '') + '</div>';
      }
    }
    return h + '</div>';
  };

  /** Bring the toggle, the open panel and the list view's section up to date. */
  SideviewEngine.prototype.renderSpecCheck = function () {
    var shown = this.specToggleShown();
    var toggle = this.container.querySelector('.sideview-pipeline-bar [data-action="show-spec-check"]');
    if (toggle) toggle.hidden = !shown;
    var panel = this.container.querySelector('.sv-spec-panel');
    if (panel && !shown && this.specOpen) {
      this.specOpen = false;
      panel.hidden = true;
      if (toggle) toggle.setAttribute('aria-expanded', 'false');
    }
    var hosts = [];
    if (panel && this.specOpen) hosts.push(panel);
    var section = this.listView ? this.listView.bodyFor('spec') : null;
    if (section) hosts.push(section);
    if (!hosts.length) return;
    var html = this.specCheckHtml();
    // redrawn only when it changed, so focus and the Copy label stay
    hosts.forEach(function (host) {
      if (host._svSpecHtml === html) return;
      host.innerHTML = html;
      host._svSpecHtml = html;
    });
  };

  /** Open a card's spec issues: the view (drawer, or the list view's section), its section in view, focus on its heading. */
  SideviewEngine.prototype.openSpecCheck = function (cardId) {
    var host;
    if (this.view === 'list' && this.listView) {
      this.renderSpecCheck();
      host = this.listView.bodyFor('spec');
    } else {
      var drawer = this.container.querySelector('.sideview-drawer');
      if (drawer) drawer.classList.remove('collapsed');
      this.activateDrawerTab('pipeline');
      if (this.specOpen) this.renderSpecCheck();
      else this.toggleSpecCheck(null, true);
      host = this.container.querySelector('.sv-spec-panel');
    }
    if (!host) return;
    var sec = cardId === null || cardId === undefined ? null :
      host.querySelector('.sv-spec-card[data-spec-card="' + cssEscape(String(cardId)) + '"]');
    var target = sec ? sec.querySelector('.sv-spec-card-head') :
      (host.querySelector('.sv-spec-unmatched') || host.querySelector('.sv-spec-check-label, .sv-spec-empty'));
    if (!target) return;
    (sec || target).scrollIntoView({ block: 'nearest' });
    target.focus({ preventScroll: true });
  };

  /** Load spec: R's file dialog (gadget only); the findings come back as sideview_spec_update. */
  SideviewEngine.prototype.loadSpec = function () {
    if (!this.send('spec_load_request', Date.now())) this.showToast('The R session is not connected.', 'warning');
  };

  /** The id of the card with this name, or null. */
  SideviewEngine.prototype.specCardIdOf = function (name) {
    var id = null;
    this.cards.forEach(function (c, k) { if (id === null && c.name === name) id = String(k); });
    return id;
  };

  /** What a card's badge says: {text, cls, title}, or null (no spec, or no finding for the card). */
  SideviewEngine.prototype.specBadgeInfo = function (cardId) {
    var spec = this.spec;
    if (!spec) return null;
    if (spec.unavailable) return { text: 'Spec: not available', cls: 'sv-spec-none', title: this.specNotice || '' };
    var f = plainObject(this.specCards[cardId]);
    if (!f) return null;
    if (f.state === 'no_match') {
      return { text: 'Spec: no match', cls: 'sv-spec-none', title: 'No dataset in ' + (spec.label || 'the spec') + ' matches this table' };
    }
    if (f.state) return { text: 'Spec: not checked', cls: 'sv-spec-none', title: String(f.message || '') };
    var n = Number(f.n_issues) || 0;
    var title = (f.dataset ? f.dataset + ' in ' : '') + (spec.label || 'the spec');
    if (!n) return { text: 'Spec: ok', cls: 'sv-spec-ok', title: title };
    return { text: 'Spec: ' + nWord(n, 'issue', 'issues'), cls: 'sv-spec-issues', title: title };
  };

  /**
   * The badge button of a card: `old` updated, or a new button (not yet on the page), or null when the
   * card has none (`old` is then removed). The text and the title are set as text, never as markup.
   */
  SideviewEngine.prototype.specBadgeButton = function (cardId, old) {
    var info = this.specBadgeInfo(cardId);
    if (!info) {
      if (old) old.remove();
      return null;
    }
    var b = old, self = this;
    if (!b) {
      b = (this.container.ownerDocument || document).createElement('button');
      b.type = 'button';
      // Enter and Space click a button: one handler serves mouse and keyboard
      b.addEventListener('click', function (e) {
        e.stopPropagation();
        self.openSpecCheck(b.getAttribute('data-spec-card'));
      });
    }
    b.setAttribute('data-spec-card', String(cardId));
    b.className = 'sideview-badge sideview-badge-spec ' + info.cls;
    b.textContent = info.text;
    b.title = info.title;
    b.setAttribute('aria-label', info.text + ', open spec issues');
    return b;
  };

  /** Create, update or remove the spec badge in a card's title bar (after the CDISC badge). */
  SideviewEngine.prototype.renderSpecBadge = function (cardMeta) {
    var el = cardMeta && cardMeta.element;
    if (!el) return;
    var old = el.querySelector('.sideview-card-header .sideview-badge-spec');
    var b = this.specBadgeButton(cardMeta.id, old);
    if (!b || b === old) return;
    var titleEl = el.querySelector('.sideview-card-header .sideview-card-title');
    var group = titleEl && titleEl.parentNode;
    if (!group) return;
    var after = group.querySelector('.sideview-badge-cdisc') || titleEl;
    group.insertBefore(b, after.nextSibling);
  };

  // What one codelist result says: the true count of distinct bad values (R lists the first 20),
  // the listed ones (a missing value is NA, not quoted) and the rows. Shared by the inspector's
  // Spec block and the Spec check view.
  function specCtBody(ct) {
    var vals = asArray(ct.bad_values).map(function (v) {
      return v === null || v === undefined ? 'NA' : '"' + String(v) + '"';
    });
    var n = Number(ct.n_bad_values);
    if (!isFinite(n) || n < vals.length) n = vals.length;
    var rows = Number(ct.n_bad_rows) || 0;
    return nWord(n, 'value', 'values') + ' not allowed: ' + vals.join(', ') + (n > vals.length ? ', ...' : '') +
      ' (' + nWord(rows, 'row', 'rows') + ')';
  }

  // The inspector's line of one codelist result (the column is the one inspected).
  function specCtText(ct) {
    return 'Codelist ' + String(ct.codelist) + ': ' + specCtBody(ct);
  }

  // The Spec line of one column of a finding, or null for a column the check leaves out (ignored).
  function specColumnText(f, column) {
    var ct = asArray(f.ct);
    for (var i = 0; i < ct.length; i++) {
      if (!ct[i] || ct[i].variable !== column) continue;
      return specCtText(ct[i]);
    }
    if (asArray(f.extra).indexOf(column) >= 0) return 'Extra (not in the spec)';
    if (asArray(f.not_checked).indexOf(column) >= 0) return 'Several codelists (value-level), not checked';
    var cl = plainObject(f.codelists);
    if (cl && Object.prototype.hasOwnProperty.call(cl, column) && cl[column] !== null) {
      return 'In the spec, codelist ' + String(cl[column]);
    }
    if (f.vars === undefined || asArray(f.vars).indexOf(column) >= 0) return 'In the spec';
    return null;
  }

  /**
   * The Spec block of one column ('inspect' or 'list'): a heading and one line, as escaped HTML;
   * '' when there is no spec, the card has no match or no result, or the check leaves the column out.
   */
  SideviewEngine.prototype.specBlockHtml = function (cardId, column, where) {
    if (!this.spec || this.spec.unavailable || cardId === null || cardId === undefined) return '';
    var f = plainObject(this.specCards[cardId]);
    if (!f || f.state) return '';
    var text = specColumnText(f, column);
    if (text === null) return '';
    var bad = /^Codelist /.test(text);
    return '<div class="sv-spec-block" data-spec-where="' + escapeHtml(where) + '">' +
      '<p class="sideview-inspect-section sv-spec-head" role="heading" aria-level="' + (where === 'list' ? '4' : '3') +
      '">Spec</p><p class="sv-spec-line' + (bad ? ' sv-spec-bad' : '') + '">' + escapeHtml(text) + '</p></div>';
  };

  /** The CDISC domain tagged on the card with this name, or null. */
  SideviewEngine.prototype.cardDomain = function (name) {
    var el = this.cardElByName(name);
    var d = el && el.dataset ? el.dataset.cdiscDomain : null;
    return d ? d : null;
  };

  /** Export codebook: R writes the file in the gadget; the widget downloads a CSV. */
  SideviewEngine.prototype.exportCodebook = function () {
    // a module is R-backed too (lazy tables, full data) but downloads the CSV in the browser
    if (this.isGadget() || (typeof this.options.ns === 'string' && this.hasR())) {
      if (!this.send('codebook_export', Date.now())) this.showToast('The R session is not connected.', 'warning');
      return;
    }
    var P = global.SideviewPipeline, self = this, rows = [];
    this.tableSchemas().forEach(function (s) {
      var x = self.cardColumns(s.name, s.columns.map(function (c) { return c.name; }), true);
      if (x.error) return;
      // a lazy card holds a preview: n is the whole table's row count, rows_profiled the preview's
      var el = self.cardElByName(s.name);
      var total = el && el.dataset.lazy ? tableRows(el) : NaN;
      s.columns.forEach(function (c, j) {
        rows.push(P.codebookRow(s.name, c.name, j + 1, x.cols[c.name], x.types[c.name] || c.type,
          { label: self.columnLabel(s.name, c.name), nTotal: isNaN(total) ? null : total,
            domain: self.cardDomain(s.name) }));
      });
    });
    if (!rows.length) { this.showToast('No tables to describe.', 'warning'); return; }
    var csv = P.codebookCsv(rows);
    this.lastCodebookCsv = csv;
    try {
      var url = URL.createObjectURL(new Blob([csv], { type: 'text/csv' }));
      var a = document.createElement('a');
      a.href = url;
      a.download = 'codebook.csv';
      document.body.appendChild(a);
      a.click();
      a.remove();
      setTimeout(function () { URL.revokeObjectURL(url); }, 1000);
      this.showToast('Codebook downloaded (' + rows.length + ' columns).', 'success');
    } catch (err) {
      this.showToast('Download blocked: ' + err.message, 'danger');
    }
  };

  /**
   * Export report: a Quarto file that explains each step. R writes it (and renders it when Quarto is
   * found) in the gadget; a module gets the text back and saves it here; the widget builds it itself.
   * Sample rows are an R option (report_rows, report_hide) the browser only reads in the widget.
   */
  SideviewEngine.prototype.exportReport = function () {
    var P = global.SideviewPipeline, self = this, p = this.pipeline;
    var on = (p.steps || []).filter(function (s) { return s.enabled !== false; });
    var steps = on.map(function (s) { return p.describe(s); });
    var code = p.compose();
    if (isNoCode(code)) code = '';
    var joins = on.filter(function (s) { return s.kind === 'join'; });
    if (this.isGadget() || (typeof this.options.ns === 'string' && this.hasR())) {
      var ok = this.send('report_export', {
        steps: steps, code: code, render: true,
        joins: joins.map(function (s) {
          return { left: s.table, right: s.right, type: s.type || 'left_join', rule: s.rule || null,
            na_never: !!s.na_never && !s.rule,
            by: (s.by || []).map(function (q) { return { left: q.left, right: q.right }; }) };
        })
      });
      if (!ok) this.showToast('The R session is not connected.', 'warning');
      return;
    }
    var nRows = Math.max(0, Math.min(20, Math.floor(Number(this.options.reportRows) || 0)));
    var hide = [].concat(this.options.reportHide || []);
    var tables = [], samples = [];
    this.tableSchemas().forEach(function (s) {
      var names = s.columns.map(function (c) { return c.name; });
      var x = self.cardColumns(s.name, names, true);
      if (x.error) return;
      var el = self.cardElByName(s.name);
      var total = el ? tableRows(el) : NaN;
      var cols = [], allMissing = [], n = 0, profiled = 0;
      s.columns.forEach(function (c, j) {
        var r = P.codebookRow(s.name, c.name, j + 1, x.cols[c.name], x.types[c.name] || c.type,
          { nTotal: isNaN(total) ? null : total });
        n = r.n;
        profiled = r.rows_profiled;
        cols.push({ name: c.name, type: r['class'], n_missing: r.n_missing, n_distinct: r.n_distinct });
        if (r.n > 0 && r.n_missing >= r.n) allMissing.push(c.name);
      });
      tables.push({ name: s.name, rows: n, rows_profiled: profiled, cols: cols.length, columns: cols, all_missing: allMissing,
        domain: self.cardDomain(s.name) });
      if (nRows > 0) {
        var body = [];
        for (var i = 0; i < Math.min(nRows, names.length ? x.cols[names[0]].length : 0); i++) {
          body.push(names.map(function (nm) {
            if (hide.indexOf(s.name + '.' + nm) >= 0) return '[hidden]';
            var v = x.cols[nm][i];
            return v === null || v === undefined ? '' : P.numText(v);
          }));
        }
        samples.push({ name: s.name, header: names, rows: body });
      }
    });
    if (!tables.length) { this.showToast('No tables to describe.', 'warning'); return; }
    var model = {
      title: 'Sideview report', date: new Date().toISOString().slice(0, 10), steps: steps, code: code,
      joins: joins.map(function (s) {
        var d = self.joinDiag[self.joinDiagSig(s)];
        return { label: s.table + ' to ' + s.right, summary: d ? P.describeDiagnostics(d, s.type, s.table) : 'Not checked.' };
      }),
      tables: tables, rows_shown: nRows, hidden: hide, samples: samples
    };
    this.lastReportQmd = P.reportQmd(model);
    try {
      downloadText(this.lastReportQmd, 'sideview-report.qmd', 'text/markdown');
      this.showToast(nRows > 0 ? 'Report downloaded. It contains data rows.' : 'Report downloaded.', nRows > 0 ? 'warning' : 'success');
    } catch (err) {
      this.showToast('Download blocked: ' + err.message, 'danger');
    }
  };

  // ---- workspace state ---------------------------------------------------------
  // The shape matches new_sideview_state() in R/state.R. Cards are matched by
  // name, so a state saved on one copy of the data restores on another.
  var STATE_VERSION = '0.3.0';

  function finiteOr(v, fallback) {
    var n = typeof v === 'number' ? v : parseFloat(v);
    return isFinite(n) ? n : fallback;
  }

  // The spec check payload passed by sideview_widget() (options.spec) or embedded by sideview_ui()
  // (<script class="sideview-spec">, JSON text), or null.
  function initialSpec(engine) {
    var s = engine.options.spec;
    if (!s) {
      var tag = engine.container.querySelector('script.sideview-spec');
      s = tag ? tag.textContent : null;
    }
    if (typeof s === 'string') s = parseJsonText(s);
    return s && typeof s === 'object' ? s : null;
  }

  // The state embedded by sideview_ui() / passed by sideview_widget(): JSON text.
  function initialState(engine) {
    var s = engine.options.state;
    if (!s) {
      var tag = engine.container.querySelector('script.sideview-state');
      s = tag ? tag.textContent : null;
    }
    if (!s) return null;
    if (typeof s !== 'string') return s;
    try { return JSON.parse(s); } catch (e) {
      engine.showToast('Saved workspace could not be read: ' + e.message, 'danger');
      return null;
    }
  }

  // The header sort and filter a card shows, as state stores them: { sorts: [], filters: [] }.
  function cardViewOf(el) {
    var vt = el && el._virtualTable;
    var sorts = [], filters = [];
    if (vt && vt.sortState && vt.sortState.colName && vt.sortState.direction && vt.sortState.direction !== 'none') {
      sorts.push({ col: vt.sortState.colName, dir: vt.sortState.direction });
    }
    if (vt && vt.currentFilter && global.SideviewPipeline.isTableOp(vt.currentFilter.operator)) {
      filters.push({ op: vt.currentFilter.operator });
    } else if (vt && vt.currentFilter && vt.currentFilter.colName) {
      filters.push(missingOptions({ col: vt.currentFilter.colName, op: vt.currentFilter.operator,
        val: String(vt.currentFilter.value) }, vt.currentFilter));
    }
    return { sorts: sorts, filters: filters };
  }

  SideviewEngine.prototype.getState = function () {
    var self = this;
    var pz = this.panzoom;
    var pan = pz && pz.getPan ? pz.getPan() : { x: 0, y: 0 };
    var cards = [];
    var access = this.accessOn();
    this.cards.forEach(function (card) {
      var el = card.element;
      if (!el) return;
      var w = el.offsetWidth, h = el.offsetHeight;
      // the list view hides the canvas: the size the card had is kept in _hiddenGeom
      var hg = self._hiddenGeom && self._hiddenGeom[card.id];
      if (!w && hg) w = hg.w;
      if (!h && hg) h = hg.h;
      var userSized = el.getAttribute('data-sv-user-sized') === 'true';
      // With the Accessible canvas on an auto card shows larger than its frozen size: the state keeps
      // the default canvas's size (the inline one), so a save opened with the switch off is the old layout.
      var accessAuto = access && !userSized && el.classList.contains('sv-sized') &&
        !el.classList.contains('is-maximized') && !el.classList.contains('is-minimized');
      if (accessAuto) {
        w = parseFloat(el.style.width) || w;
        h = parseFloat(el.style.height) || h;
      } else if (el.classList.contains('is-maximized') && el._svRestore) {
        w = parseFloat(el._svRestore.style.width) || null;
        h = parseFloat(el._svRestore.style.height) || null;
      } else if (el.classList.contains('is-minimized')) {
        h = parseFloat(el._svRestoreHeight) || null;
      }
      var view = cardViewOf(el);
      var sorts = view.sorts, filters = view.filters;
      var entry = {
        id: card.id,
        name: card.name,
        x: parseFloat(el.style.left) || 0,
        y: parseFloat(el.style.top) || 0,
        width: w || null,
        height: h || null,
        minimized: el.classList.contains('is-minimized'),
        sorts: sorts,
        filters: filters
      };
      // optional (no schema bump): a card sized by hand keeps its size with the Accessible canvas on
      if (userSized) entry.user_sized = true;
      cards.push(entry);
    });
    var state = {
      version: STATE_VERSION,
      canvas: { zoom: pz ? pz.getScale() : 1, pan_x: pan.x || 0, pan_y: pan.y || 0 },
      cards: cards,
      connections: this.connections.map(function (c) {
        return { from_table: c.fromTable, from_col: c.fromCol, to_table: c.toTable, to_col: c.toCol,
          join_type: c.type || 'left_join' };
      }),
      pipeline: {
        code: isNoCode(this.generatedCode) ? '' : this.generatedCode,
        active_tab: this.activeDrawerTab || 'pipeline',
        steps: this.pipeline.toJSON().steps,
        pipe: this.pipeline.pipe,
        style: this.pipeline.style
      },
      view: { labels_row: !!this.labelsRow, mode: this.view }
    };
    // optional (no schema bump): the validation rules, left out when there are none
    if (this.rules.length) state.rules = JSON.parse(JSON.stringify(this.rules));
    return state;
  };

  // Show a saved sort / filter in a card's preview (the pipeline steps are
  // restored separately, so nothing is recorded here).
  SideviewEngine.prototype.applyCardView = function (el, sort, filter) {
    var table = el.querySelector('.sideview-table');
    var vt = table && table._virtualTable;
    if (!vt) return;
    var thFor = function (cls, col) {
      var b = col ? table.querySelector('thead .' + cls + '[data-col-name="' + cssEscape(col) + '"]') : null;
      return b ? { btn: b, th: b.closest('th') } : null;
    };
    var s = sort && thFor('sideview-sort-btn', sort.col);
    if (s && s.th && (sort.dir === 'asc' || sort.dir === 'desc')) {
      s.th.dataset.sortState = sort.dir;
      s.btn.classList.add('active');
      setIcon(s.btn, sort.dir === 'asc' ? 'sortAsc' : 'sortDesc');
      vt.sort(s.th.cellIndex, sort.col, sort.dir);
    }
    if (filter && global.SideviewPipeline.isTableOp(filter.op)) {
      vt.filter(-1, null, filter.op, '');
      return;
    }
    var f = filter && thFor('sideview-filter-btn', filter.col);
    if (f && f.th && filter.op && filter.val !== undefined && filter.val !== null) {
      f.btn.classList.add('active');
      vt.filter(f.th.cellIndex, filter.col, filter.op, String(filter.val), filter);
    }
  };

  /** A saved card's place, size, collapsed state and header sort / filter, put on a card of the canvas. */
  SideviewEngine.prototype.restoreCardGeometry = function (card, s) {
    var self = this;
    var el = card.element;
    if (el.classList.contains('is-maximized')) self.toggleMaximizeCard(el, el.querySelector('[data-action="maximize-card"]'));
    var x = finiteOr(s.x, null), y = finiteOr(s.y, null);
    if (x !== null) { el.style.left = x + 'px'; card.x = x; }
    if (y !== null) { el.style.top = y + 'px'; card.y = y; }
    var w = finiteOr(s.width, 0), h = finiteOr(s.height, 0);
    if (el.classList.contains('is-minimized')) self.toggleMinimizeCard(el, el.querySelector('[data-action="minimize-card"]'));
    if (w > 0) el.style.width = w + 'px';
    if (h > 0) el.style.height = h + 'px';
    if (w > 0 && h > 0) {
      el.classList.add('sv-sized');
      // the saved size is the user's own (user_sized) or the default canvas's
      if (s.user_sized === true) el.setAttribute('data-sv-user-sized', 'true');
      else el.removeAttribute('data-sv-user-sized');
    }
    delete el.dataset.autoPlace;
    if (s.minimized === true) self.toggleMinimizeCard(el, el.querySelector('[data-action="minimize-card"]'));
    self.applyCardView(el, asArray(s.sorts)[0], asArray(s.filters)[0]);
    this.scheduleConnectorUpdate();
  };

  /**
   * Restore a saved workspace: card geometry, preview sorts/filters, joins,
   * pipeline steps and the view. Returns { restored, missing } card names.
   */
  SideviewEngine.prototype.applyState = function (state, opts) {
    var self = this;
    var out = { restored: [], missing: [], derived: [] };
    if (!state || typeof state !== 'object') return out;
    var byName = {};
    this.cards.forEach(function (card) { byName[card.name] = card; });

    // the tables a saved pipeline writes with derive steps: R builds those cards after the state is applied
    // (reconcileDerived), and each takes its saved place when it comes
    var derivedNames = {};
    asArray(state.pipeline && state.pipeline.steps).forEach(function (st) {
      if (st && st.kind === 'derive' && st.table) derivedNames[String(st.table)] = true;
    });
    asArray(state.cards).forEach(function (s) {
      if (!s || !s.name) return;
      var card = byName[s.name];
      if (!card || !card.element) {
        if (derivedNames[String(s.name)]) {
          self._pendingGeo[String(s.name)] = s;
          out.derived.push(String(s.name));
          // at start, R may still be sending the derived cards it built: wait for them before asking again
          if (!self._constructed) self._deriveSkip[String(s.name)] = true;
        } else {
          out.missing.push(String(s.name));
        }
        return;
      }
      self.restoreCardGeometry(card, s);
      out.restored.push(card.name);
    });
    if (!this._constructed && Object.keys(this._deriveSkip).length && !this._deriveSkipTimer) {
      this._deriveSkipTimer = setTimeout(function () {
        self._deriveSkipTimer = null;
        self._deriveSkip = {};
        self.reconcileDerived();
      }, 4000);
    }

    var prevRestored = null;
    asArray(state.connections).forEach(function (c) {
      if (!c) return;
      var from = self.findPortElement(c.from_table, c.from_col);
      var to = self.findPortElement(c.to_table, c.to_col);
      if (!from || !to) return;
      var fromCard = from.closest('.sideview-card'), toCard = to.closest('.sideview-card');
      self.addConnection({
        fromCard: fromCard.dataset.cardId, fromTable: c.from_table, fromCol: c.from_col, fromElement: from,
        toCard: toCard.dataset.cardId, toTable: c.to_table, toCol: c.to_col, toElement: to,
        type: c.join_type || 'left_join'
      });
      // consecutive keys of one table pair were one key set: they share its pattern
      var made = self.connections[self.connections.length - 1];
      if (prevRestored && prevRestored.fromTable === c.from_table && prevRestored.toTable === c.to_table) {
        made.path.dataset.svPat = prevRestored.path.dataset.svPat;
      }
      prevRestored = made;
    });

    var p = state.pipeline || {};
    if (state.pipeline) {
      // merge checks are asked again, with each step's plan, when the loaded pipeline renders
      // the pipeline forgets its combine_supp fields too (no render: loading the steps renders)
      this.pipeline.suppCombine = {};
      this.suppChecks = {};
      this.suppReq = {};
      this.suppPending = {};
      this.reportFocus = null;
    }
    if (Array.isArray(p.steps)) {
      // a state's style wins over code_style; one without a style is dplyr (load() does both)
      this.pipeline.load({ steps: p.steps, pipe: p.pipe, style: p.style });
    } else if (!isNoCode(p.code)) {
      // Version 0.2.0 files carry only the code, and no style: dplyr.
      this.pipeline.setStyle('dplyr');
      this.pipeline.replaceWithCode(String(p.code).trim(), 'restore');
    } else if (state.pipeline) {
      this.pipeline.setStyle(p.style);
    }
    if (p.pipe) this.pipeline.setPipe(p.pipe);
    // A restored workspace starts a fresh undo history.
    this.pipeline.undoStack = [];
    this.pipeline.redoStack = [];
    this.renderPipeline();
    if (p.active_tab && this.container.querySelector('.sideview-drawer-tab[data-tab="' + cssEscape(p.active_tab) + '"]')) {
      this.activateDrawerTab(p.active_tab);
    }

    // validation rules: a state that has them replaces them; a workspace without any clears them. A rule
    // for a table or column that is not on this canvas is kept (it is checked, or left out, when used).
    if (Array.isArray(state.rules) || state.pipeline) {
      this.rules = asArray(state.rules).map(normalizeRule).filter(Boolean);
      this.ruleChecks = {};
      this.rulePending = {};
      this.renderRules();
    }

    var cv = state.canvas || {};
    var pz = this.panzoom;
    if (pz && typeof pz.zoom === 'function' && typeof pz.pan === 'function') {
      var zoom = Math.min(Math.max(finiteOr(cv.zoom, 1), this.minScaleNow()), this.options.maxScale);
      pz.zoom(zoom);
      pz.pan(finiteOr(cv.pan_x, 0), finiteOr(cv.pan_y, 0));
    }
    if (state.view && typeof state.view === 'object' && typeof state.view.labels_row === 'boolean') {
      this.toggleLabelsRow(state.view.labels_row);
    }
    // A saved view.mode wins over the `view` argument. At start it is applied once the first layout is
    // done (the constructor), later (Open) at once; a missing or unknown mode changes nothing.
    var vm = state.view && typeof state.view === 'object' ? state.view.mode : null;
    if (vm === 'canvas' || vm === 'list') {
      // a state pushed from R must not move the user's focus or announce; the user's own Open does
      if (this._constructed) this.setView(vm, opts && opts.silent ? { silent: true } : undefined); else this._pendingView = vm;
    }
    // Keep the saved view: the first layout only places cards the state lacks.
    if (out.restored.length) this._restoredView = true;
    // A saved page has no R to build derived tables: their steps stay in the file and in the code (deriveLive needs the inputs only); the tables are not shown.
    if (!this.hasR() && Array.isArray(p.steps) && p.steps.some(function (st) { return st && st.kind === 'derive'; })) {
      this.showToast('Derived tables are not shown in a saved page; their steps stay in the generated code.', 'info');
    }
    this.scheduleConnectorUpdate();
    return out;
  };

  // Second header row of variable labels (the L key). A card without labels
  // gets no row at all, not an empty one. Cells are td, so the th-based code
  // (column index, ports, sort) never sees them.
  SideviewEngine.prototype.syncLabelsRow = function (card) {
    var el = card && card.element;
    var thead = el && el.querySelector('.sideview-table thead');
    if (!thead) return;
    var old = thead.querySelector('.sv-label-row');
    if (old) old.parentNode.removeChild(old);
    var labels = card.colLabels;
    if (!this.labelsRow || !labels || typeof labels !== 'object') return;
    var ths = thead.querySelectorAll('th[data-col-name]');
    var any = false;
    var tr = document.createElement('tr');
    tr.className = 'sv-label-row';
    for (var i = 0; i < ths.length; i++) {
      var lab = labels[ths[i].dataset.colName];
      var td = document.createElement('td');
      td.className = 'sv-label-cell';
      if (lab !== undefined && lab !== null && String(lab) !== '') {
        td.textContent = String(lab);
        td.title = String(lab);
        any = true;
      }
      tr.appendChild(td);
    }
    if (!any) return;
    thead.appendChild(tr);
    // The label cells stick just under the column-name row.
    var first = ths.length ? ths[0].parentNode : null;
    var h = first && first.offsetHeight;
    if (h && typeof el.style.setProperty === 'function') el.style.setProperty('--sv-th-row-h', h + 'px');
  };

  SideviewEngine.prototype.toggleLabelsRow = function (show) {
    var self = this;
    if (show === undefined) show = !this.labelsRow;
    this.labelsRow = !!show;
    this.cards.forEach(function (card) {
      self.syncLabelsRow(card);
      if (card.element && card.element._virtualTable) card.element._virtualTable.render();
    });
    this.scheduleConnectorUpdate();
    this.scheduleSnapshot();
    return this.labelsRow;
  };

  function stateSummary(out) {
    var msg = 'Restored ' + out.restored.length + ' card' + (out.restored.length === 1 ? '' : 's');
    var nd = (out.derived || []).length;
    if (nd) msg += '; ' + nd + ' derived table' + (nd === 1 ? '' : 's') + ' to rebuild';
    if (out.missing.length) msg += '; not on this canvas: ' + out.missing.join(', ');
    return msg;
  }

  /** Open a workspace into the running canvas (replaces joins and pipeline). */
  SideviewEngine.prototype.openState = function (state) {
    this.clearOperations(true);
    var out = this.applyState(state);
    this.showToast(stateSummary(out), out.missing.length ? 'warning' : 'success');
    // derived tables the state writes are asked of R now that its steps and cards are in
    this.reconcileDerived();
    return out;
  };

  function downloadText(text, filename, type) {
    var url = URL.createObjectURL(new Blob([text], { type: type }));
    var a = document.createElement('a');
    a.href = url;
    a.download = filename;
    document.body.appendChild(a);
    a.click();
    a.remove();
    setTimeout(function () { URL.revokeObjectURL(url); }, 1000);
  }

  /** Save: R writes the file in the gadget (RStudio dialog); the widget downloads JSON. */
  SideviewEngine.prototype.saveWorkspace = function () {
    var json = JSON.stringify(this.getState(), null, 2);
    this.lastStateJson = json;
    if (this.isGadget()) {
      if (!this.send('state_save', { json: json, nonce: Date.now() })) {
        this.showToast('The R session is not connected.', 'warning');
      }
      return;
    }
    try {
      downloadText(json, 'sideview-workspace.json', 'application/json');
      this.showToast('Workspace downloaded (sideview-workspace.json).', 'success');
    } catch (err) {
      this.showToast('Download blocked: ' + err.message, 'danger');
    }
  };

  /** Open: RStudio's dialog through R when there is one, else the browser's file picker. */
  SideviewEngine.prototype.openWorkspace = function () {
    var self = this;
    if (this.isGadget() && this.container.getAttribute('data-sv-file-dialog') === 'r') {
      if (!self.send('state_open_request', Date.now())) this.showToast('The R session is not connected.', 'warning');
      return;
    }
    var input = document.createElement('input');
    input.type = 'file';
    input.accept = '.json,application/json';
    input.style.display = 'none';
    input.addEventListener('change', function () {
      var file = input.files && input.files[0];
      if (input.parentNode) input.parentNode.removeChild(input);
      if (!file) return;
      var reader = new FileReader();
      reader.onload = function () {
        try {
          self.openState(JSON.parse(String(reader.result)));
        } catch (err) {
          self.showToast('Not a sideview workspace: ' + err.message, 'danger');
        }
      };
      reader.readAsText(file);
    });
    this.container.appendChild(input);
    input.click();
  };

  /** The id of a pipeline step's list item: one per step, safe for any table name. */
  SideviewEngine.prototype.stepElId = function (s) {
    var raw = String(s.id);
    var safe = raw.replace(/[^A-Za-z0-9_-]/g, '_');
    if (safe !== raw) {
      // two different ids must not collapse into one: add a hash of the original
      var h = 0;
      for (var i = 0; i < raw.length; i++) h = (Math.imul(h, 31) + raw.charCodeAt(i)) | 0;
      safe += '-' + (h >>> 0).toString(36);
    }
    return (typeof this.options.ns === 'string' ? this.options.ns : '') + 'sv-step-' + safe;
  };

  /** A drawer pane node, wherever it is now (the drawer, or the list view after movePanes('list')). */
  SideviewEngine.prototype.paneNode = function (id) {
    return this.container.querySelector('[data-pane="' + id + '"]');
  };

  /** Does a builder show other tables than the cards now on the canvas? */
  SideviewEngine.prototype.builderStale = function (pane) {
    if (pane.querySelector('[data-builder="stack"]')) return this.stackStale(pane);
    if (pane.querySelector('[data-builder="compare"]')) return this.compareStale(pane);
    var sel = pane.querySelector('select[data-field="table"]');
    var names = this.tableSchemas().map(function (t) { return t.name; });
    if (!names.length) return !!sel;
    if (!sel) return true;
    var have = Array.prototype.map.call(sel.options, function (o) { return o.value; });
    return have.join('\u0001') !== names.join('\u0001');
  };

  /** List mode: builders follow the cards. Only a builder that shows other tables is drawn again. */
  SideviewEngine.prototype.refreshBuilders = function () {
    if (this.view !== 'list' || !this._movedPanes || !this._movedPanes.length) return;
    var self = this;
    Object.keys(BUILDER_TABS).forEach(function (kind) {
      var pane = self.paneNode(kind);
      if (pane && self.builderStale(pane)) self.renderBuilder(kind, undefined, true);
    });
  };

  /** Put one moved pane node back where it came from (used when its list section goes away). */
  SideviewEngine.prototype.unmovePane = function (node) {
    var moved = this._movedPanes || [];
    for (var i = moved.length - 1; i >= 0; i--) {
      if (moved[i].node !== node) continue;
      var r = moved.splice(i, 1)[0];
      if (r.parent) r.parent.insertBefore(r.node, r.next && r.next.parentNode === r.parent ? r.next : null);
      r.node.style.display = r.display;
      return true;
    }
    return false;
  };

  /**
   * Move the drawer's own pane nodes (never clones, so typed text, handlers and focus stay) into the list
   * view's sections ('list') or back to the exact place they came from ('drawer'). The drawer shell is
   * hidden while its panes are away. Idempotent: a node already moved is left where it is.
   */
  SideviewEngine.prototype.movePanes = function (target) {
    var self = this;
    var moved = this._movedPanes || (this._movedPanes = []);
    var drawer = this.container.querySelector('.sideview-drawer');
    if (target === 'drawer') {
      // a stack: the last node moved is the first put back, so every next sibling is in place again
      while (moved.length) {
        var r = moved.pop();
        if (r.parent) r.parent.insertBefore(r.node, r.next && r.next.parentNode === r.parent ? r.next : null);
        r.node.style.display = r.display;
      }
      if (drawer) drawer.removeAttribute('hidden');
      return;
    }
    var lv = this.listView;
    if (target !== 'list' || !lv || lv._destroyed) return;
    var put = function (node, host) {
      if (!node || !host) return;
      for (var i = 0; i < moved.length; i++) if (moved[i].node === node) return;
      moved.push({ node: node, parent: node.parentNode, next: node.nextSibling, display: node.style.display });
      node.style.display = '';
      host.appendChild(node);
    };
    Object.keys(BUILDER_TABS).forEach(function (kind) {
      var pane = self.paneNode(kind);
      if (!pane) return;
      if (!pane.querySelector('.sideview-builder') || self.builderStale(pane)) self.renderBuilder(kind);
      put(pane, lv.builderHost(kind));
    });
    put(this.paneNode('pipeline'), lv.bodyFor('pipeline'));
    // the code area and its buttons leave the drawer too
    // by its code element: the Data model view's block has the same class and comes first
    var codeText = this.container.querySelector('.sideview-code-text');
    put(codeText && codeText.closest('.sideview-code-block'), lv.bodyFor('code'));
    put(this.container.querySelector('.sideview-drawer-actions'), lv.bodyFor('code'));
    if (lv.bodyFor('copilot')) put(this.paneNode('chat'), lv.bodyFor('copilot'));
    if (drawer) drawer.hidden = true;
  };

  /**
   * Open a builder (filter, arrange, mutate, recode, summarise) with an optional preset
   * ({ table, column }). In the list view: focus its heading, fill the selects and focus the first
   * empty field. On the canvas: open the drawer on its tab (the same preset applies).
   */
  SideviewEngine.prototype.openBuilder = function (kind, preset) {
    if (!BUILDER_TABS[kind]) return false;
    preset = preset || {};
    var listMode = this.view === 'list';
    var heading = null;
    if (listMode) {
      this.movePanes('list');
      heading = this.listView && this.listView.builderHeading(kind);
    } else {
      var drawer = this.container.querySelector('.sideview-drawer');
      if (drawer) drawer.classList.remove('collapsed');
      this.activateDrawerTab(kind);
    }
    var pane = this.paneNode(kind);
    if (!pane) return false;
    var tableSel = pane.querySelector('select[data-field="table"]');
    if (preset.table && tableSel && tableSel.value !== preset.table &&
        Array.prototype.some.call(tableSel.options, function (o) { return o.value === preset.table; })) {
      this.renderBuilder(kind, preset.table);
    }
    var builder = pane.querySelector('.sideview-builder');
    if (builder && preset.column) {
      var colSel = builder.querySelector('[data-field="col"]');
      if (colSel && Array.prototype.some.call(colSel.options, function (o) { return o.value === preset.column; })) {
        colSel.value = preset.column;
        var firstRow = kind === 'filter' ? colSel.closest('.sideview-builder-row') : null;
        if (firstRow) this.refreshFilterRow(firstRow);
      }
    }
    if (listMode && heading) { try { heading.focus({ preventScroll: false }); } catch (e) { heading.focus(); } }
    var fields = builder ? Array.prototype.slice.call(builder.querySelectorAll('input[data-field], textarea[data-field]')) : [];
    fields = fields.filter(function (f) { return !f.closest('[hidden]') && f.type !== 'checkbox'; });
    var empty = fields.filter(function (f) { return !f.value; })[0] || fields[0] || null;
    if (empty) { try { empty.focus({ preventScroll: false }); } catch (e2) { empty.focus(); } }
    return true;
  };

  /**
   * Draw a builder. With preserve, what was typed or picked in the old one comes back (by field name and
   * position; a choice that no longer exists is dropped), and so does focus.
   */
  SideviewEngine.prototype.renderBuilder = function (kind, keepTable, preserve) {
    var self = this;
    var pane = this.paneNode(kind);
    if (!pane) return;
    if (kind === 'stack') { this.renderStackBuilder(pane); return; }
    if (kind === 'compare') { this.renderCompareBuilder(pane); return; }
    var saved = null, focusAt = null;
    if (preserve) {
      saved = [];
      var seen = {};
      var act = document.activeElement;
      pane.querySelectorAll('[data-field]').forEach(function (f) {
        var n = seen[f.dataset.field] = (seen[f.dataset.field] || 0) + 1;
        saved.push({ f: f.dataset.field, n: n, v: f.type === 'checkbox' ? f.checked : f.value });
        if (f === act) focusAt = { f: f.dataset.field, n: n };
      });
      saved.rows = pane.querySelectorAll('.sideview-builder-row').length;
    }
    var schemas = this.tableSchemas();
    if (!schemas.length) {
      pane.innerHTML = '<p class="sideview-drawer-desc">Add a table to the canvas to build steps.</p>';
      return;
    }
    var prev = pane.querySelector('[data-field="table"]');
    var tableName = keepTable || (prev ? prev.value : '') || this.builderTable || schemas[0].name;
    var schema = schemas.filter(function (t) { return t.name === tableName; })[0] || schemas[0];
    var cols = schema.columns;
    var names = cols.map(function (c) { return c.name; });
    var head = '<label class="sideview-builder-field">Table <select data-field="table">' +
      optionList(schemas.map(function (t) { return t.name; }), schema.name) + '</select></label>';
    var body = '';
    var submit = 'Add step';
    if (kind === 'filter') {
      body = '<label class="sideview-builder-field">Keep rows matching <select data-field="combine">' +
        optionList([{ value: 'and', label: 'all conditions (AND)' }, { value: 'or', label: 'any condition (OR)' }]) +
        '</select></label><div class="sideview-builder-rows">' + this.builderRow('filter', cols) + '</div>' +
        '<button type="button" class="sideview-btn" data-builder-action="add-row">' + icon('plus') + ' Condition</button>';
      submit = 'Add filter step';
    } else if (kind === 'arrange') {
      body = '<div class="sideview-builder-rows">' + this.builderRow('arrange', cols) + '</div>' +
        '<button type="button" class="sideview-btn" data-builder-action="add-row">' + icon('plus') + ' Column</button>' +
        '<p class="sideview-builder-hint">Replaces any earlier sort of this table, like a header sort does.</p>';
      submit = 'Add arrange step';
    } else if (kind === 'mutate') {
      body = '<label class="sideview-builder-field">New or existing column <input type="text" data-field="name" placeholder="e.g. bmi" /></label>' +
        '<label class="sideview-builder-field">R expression <textarea data-field="expr" rows="3" spellcheck="false" placeholder="e.g. weight / (height / 100)^2"></textarea></label>' +
        '<div class="sideview-col-chips" aria-label="Insert a column name">' + names.map(function (nm) {
          return '<button type="button" class="sideview-col-chip" data-builder-action="insert-col" data-col="' + escapeHtml(nm) + '">' + escapeHtml(nm) + '</button>';
        }).join('') + '</div>';
      submit = 'Add mutate step';
    } else if (kind === 'recode') {
      body = '<label class="sideview-builder-field">Column <select data-field="col">' + optionList(names) + '</select></label>' +
        '<label class="sideview-builder-field">Value map, one per line (<code>old = new</code>) ' +
        '<textarea data-field="map" rows="4" spellcheck="false" placeholder="M = Male&#10;F = Female&#10;NA = Unknown"></textarea></label>' +
        '<p class="sideview-builder-hint">Values not listed are kept as they are.</p>';
      submit = 'Add recode step';
    } else if (kind === 'summarise') {
      body = '<label class="sideview-builder-field">Group by <select data-field="groups" multiple size="4">' + optionList(names) + '</select></label>' +
        '<div class="sideview-builder-rows">' + this.builderRow('summarise', cols) + '</div>' +
        '<button type="button" class="sideview-btn" data-builder-action="add-row">' + icon('plus') + ' Summary</button>';
      submit = 'Add summarise step';
    }
    pane.innerHTML = '<div class="sideview-builder" data-builder="' + kind + '">' + head + body +
      '<div class="sideview-builder-actions"><button type="button" class="sideview-btn sideview-btn-primary" data-builder-action="submit">' +
      submit + '</button></div></div>';
    if (saved) {
      var b = pane.querySelector('.sideview-builder');
      var rowsEl = b && b.querySelector('.sideview-builder-rows');
      while (rowsEl && b.querySelectorAll('.sideview-builder-row').length < saved.rows) {
        rowsEl.insertAdjacentHTML('beforeend', this.builderRow(kind, cols));
      }
      var cnt = {};
      var byKey = {};
      b.querySelectorAll('[data-field]').forEach(function (f) {
        var n = cnt[f.dataset.field] = (cnt[f.dataset.field] || 0) + 1;
        byKey[f.dataset.field + '#' + n] = f;
      });
      saved.forEach(function (sv) {
        var f = byKey[sv.f + '#' + sv.n];
        if (!f || sv.f === 'table') return;
        if (f.tagName === 'SELECT' && !f.multiple) {
          if (Array.prototype.some.call(f.options, function (o) { return o.value === sv.v; })) f.value = sv.v;
        } else if (f.type === 'checkbox') {
          f.checked = sv.v;
        } else if (f.tagName !== 'SELECT') {
          f.value = sv.v;
        }
      });
      if (kind === 'filter') b.querySelectorAll('.sideview-builder-row').forEach(function (r) { self.refreshFilterRow(r); });
      var back = focusAt && byKey[focusAt.f + '#' + focusAt.n];
      if (back) { try { back.focus({ preventScroll: true }); } catch (e) { back.focus(); } }
    }
  };

  // ---- Stack tab (D2): pick 2 to 8 cards, check their columns in R, open the stacked card ----
  // State lives on the engine (this._stack), so a re-render, a tab switch or movePanes() keeps it.
  var STACK_MAX = 8;

  SideviewEngine.prototype.stackState = function () {
    return this._stack || (this._stack = { picked: [], fixes: [], reply: null, latest: null, error: null, pending: false });
  };

  /** A change of the picked cards drops the fixes and what an earlier reply said. */
  SideviewEngine.prototype.stackReset = function () {
    var st = this.stackState();
    st.fixes = [];
    st.reply = null;
    st.error = null;
    st.latest = null;
    st.pending = false;
  };

  SideviewEngine.prototype.stackCardNames = function () {
    return this.tableSchemas().map(function (t) { return t.name; });
  };

  /** A card came or went: a picked card that left drops out and the reply with it; the picker follows the cards. */
  SideviewEngine.prototype.stackCardsChanged = function () {
    if (!this._stack) return;
    var st = this._stack;
    var names = this.stackCardNames();
    var kept = st.picked.filter(function (n) { return names.indexOf(n) >= 0; });
    if (kept.length !== st.picked.length) {
      st.picked = kept;
      this.stackReset();
    }
    var pane = this.paneNode('stack');
    if (pane && pane.querySelector('.sideview-stack') && this.stackStale(pane)) {
      var key = this.stackFocusKey(pane);
      this.renderStackBuilder(pane);
      this.stackRestoreFocus(pane, key);
    }
  };

  /** The data-stack-key of the focused control inside the Stack pane, else null (focus is elsewhere). */
  SideviewEngine.prototype.stackFocusKey = function (pane) {
    var a = document.activeElement;
    if (!pane || !a || !pane.contains(a) || !a.getAttribute) return null;
    return a.getAttribute('data-stack-key') || (a.hasAttribute('data-stack-pick') ? 'pick:' + a.getAttribute('data-stack-pick') : null);
  };

  /** Put focus back after a re-render; falls back to the Check button when the control is gone. */
  SideviewEngine.prototype.stackRestoreFocus = function (pane, key) {
    if (!key) return;
    var els = pane.querySelectorAll('[data-stack-key],[data-stack-pick]');
    var back = Array.prototype.filter.call(els, function (el) {
      var k = el.getAttribute('data-stack-key') || 'pick:' + el.getAttribute('data-stack-pick');
      return k === key;
    })[0] || pane.querySelector('[data-stack-action="check"]');
    if (back && !back.disabled) { try { back.focus({ preventScroll: true }); } catch (e) { back.focus(); } }
  };

  SideviewEngine.prototype.stackStale = function (pane) {
    var b = pane.querySelector('.sideview-stack');
    var have = b ? b.getAttribute('data-cards') : null;
    return have === null || have !== JSON.stringify(this.stackCardNames());
  };

  function stackFixKey(column, action) { return JSON.stringify([action, column]); }

  SideviewEngine.prototype.stackSetFix = function (column, action, to, isDefault) {
    var st = this.stackState();
    var key = stackFixKey(column, action);
    st.fixes = st.fixes.filter(function (f) { return stackFixKey(f.column, f.action) !== key; });
    if (!isDefault) st.fixes.push({ column: column, action: action, to: to });
  };

  SideviewEngine.prototype.requestStackCheck = function (tables, fixes) {
    var st = this.stackState();
    tables = asArray(tables).map(String);
    fixes = asArray(fixes);
    // a short sequence id (R caps ids at 200 characters): only the reply to the latest request is drawn
    this._stackSeq = (this._stackSeq || 0) + 1;
    var id = 'sk' + this._stackSeq + '_' + Date.now().toString(36);
    st.latest = id;
    st.pending = true;
    st.error = null;
    if (!this.send('stack_check_request', { id: id, tables: tables, fixes: fixes })) {
      st.pending = false;
      st.latest = null;
      this.showToast('The R session is not connected.', 'warning');
      this.renderStackResult();
      return null;
    }
    this.renderStackResult();
    return id;
  };

  /** A sideview_stack_check reply; one that is not for the latest request is ignored. */
  SideviewEngine.prototype.onStackCheck = function (data) {
    var st = this._stack;
    if (!st || !data || data.id === undefined || data.id === null || String(data.id) !== st.latest) return;
    st.pending = false;
    if (data.error) {
      st.reply = null;
      st.error = String(data.error);
      this.renderStackResult();
      this.announce(st.error, { assertive: true });
      return;
    }
    st.error = null;
    st.reply = data;
    this.renderStackResult();
    var lines = asArray(data.text);
    if (lines.length) this.announce(String(lines[0]), { coalesce: 'stack-check' });
  };

  SideviewEngine.prototype.stackOpen = function () {
    var st = this.stackState();
    if (!st.reply || st.pending || st.picked.length < 2) return false;
    return this.requestDerive({
      op: 'stack', inputs: st.picked.slice(), args: { fixes: sortedFixes(st.fixes) },
      n: st.reply.n_rows, label: String(st.reply.open_label || 'Open stacked card')
    });
  };

  SideviewEngine.prototype.stackId = function (part) {
    return (typeof this.options.ns === 'string' ? this.options.ns : '') + 'sv-stack-' + part;
  };

  SideviewEngine.prototype.stackPickHtml = function (names) {
    var st = this.stackState();
    var full = st.picked.length >= STACK_MAX;
    var cards = names.map(function (n) {
      var on = st.picked.indexOf(n) >= 0;
      return '<li class="sideview-stack-card"><label><input type="checkbox" data-stack-pick="' + escapeHtml(n) + '"' +
        (on ? ' checked' : '') + (!on && full ? ' disabled' : '') + ' /> <span>' + escapeHtml(n) + '</span></label></li>';
    }).join('');
    var order = st.picked.map(function (n) { return '<li>' + escapeHtml(n) + '</li>'; }).join('');
    var hintId = this.stackId('hint');
    return '<fieldset class="sideview-stack-picker"><legend>Tables to stack</legend>' +
      '<ul class="sideview-stack-cards">' + cards + '</ul></fieldset>' +
      '<div class="sideview-stack-order-box"><span class="sideview-builder-hint" id="' + hintId + '">' +
      (st.picked.length ? 'Stack order, first on top:' : 'Tick 2 to ' + STACK_MAX + ' tables. The order you tick them is the stack order.') +
      '</span>' + (order ? '<ol class="sideview-stack-order" aria-labelledby="' + hintId + '">' + order + '</ol>' : '') + '</div>';
  };

  SideviewEngine.prototype.renderStackBuilder = function (pane) {
    var st = this.stackState();
    var names = this.stackCardNames();
    var kept = st.picked.filter(function (n) { return names.indexOf(n) >= 0; });
    if (kept.length !== st.picked.length) { st.picked = kept; this.stackReset(); }
    if (names.length < 2) {
      pane.innerHTML = '<p class="sideview-drawer-desc">Add at least two tables to the canvas to stack them.</p>';
      return;
    }
    pane.innerHTML = '<div class="sideview-builder sideview-stack" data-builder="stack" data-cards="' +
      escapeHtml(JSON.stringify(names)) + '">' + this.stackPickHtml(names) +
      '<div class="sideview-builder-actions sideview-stack-actions"><button type="button" class="sideview-btn sideview-btn-primary" ' +
      'data-stack-action="check"' + (st.picked.length < 2 ? ' disabled' : '') + '>Check columns</button></div>' +
      '<div class="sideview-stack-result" data-stack-result></div></div>';
    this.wireStackPane(pane);
    this.renderStackResult();
  };

  SideviewEngine.prototype.wireStackPane = function (pane) {
    if (pane._svStackWired) return;
    pane._svStackWired = true;
    var self = this;
    pane.addEventListener('change', function (e) {
      var t = e.target;
      if (!t || !t.getAttribute) return;
      var st = self.stackState();
      if (t.hasAttribute('data-stack-pick')) {
        var n = t.getAttribute('data-stack-pick');
        st.picked = st.picked.filter(function (x) { return x !== n; });
        if (t.checked && st.picked.length < STACK_MAX) st.picked.push(n);
        self.stackReset();
        self.renderStackBuilder(pane);
        var again = Array.prototype.filter.call(pane.querySelectorAll('[data-stack-pick]'), function (c) {
          return c.getAttribute('data-stack-pick') === n;
        })[0];
        if (again) again.focus();
        return;
      }
      if (t.hasAttribute('data-stack-cast')) {
        self.stackSetFix(t.getAttribute('data-stack-cast'), 'cast', t.value, t.value === t.getAttribute('data-default'));
        self.stackRecheck();
      } else if (t.hasAttribute('data-stack-rename')) {
        var from = t.getAttribute('data-stack-rename');
        self.stackSetFix(from, 'rename', t.getAttribute('data-to'), !t.checked);
        // once X is renamed it is no longer a column of its own: a cast picked for X would be stale
        if (t.checked) st.fixes = st.fixes.filter(function (f) { return !(f.action === 'cast' && f.column === from); });
        self.stackRecheck();
      }
    });
    pane.addEventListener('click', function (e) {
      var btn = e.target && e.target.closest ? e.target.closest('[data-stack-action]') : null;
      if (!btn || btn.disabled) return;
      var st = self.stackState();
      var act = btn.getAttribute('data-stack-action');
      if (act === 'check') self.requestStackCheck(st.picked, st.fixes);
      else if (act === 'open') self.stackOpen();
      else if (act === 'clear') { st.fixes = []; self.stackRecheck(); }
    });
  };

  /** A fix changed: ask again, so the counts always match what Open builds. */
  SideviewEngine.prototype.stackRecheck = function () {
    var st = this.stackState();
    var a = document.activeElement;
    var k = a && a.getAttribute ? a.getAttribute('data-stack-key') : null;
    this._stackFocus = k || null;
    this.requestStackCheck(st.picked, st.fixes);
  };

  SideviewEngine.prototype.stackResultHtml = function () {
    var st = this.stackState();
    var out = '';
    if (st.pending) out += '<p class="sideview-builder-hint" role="status">Checking the columns in R.</p>';
    if (st.error) {
      out += '<p class="sideview-stack-error" role="alert">' + escapeHtml(st.error) + '</p>';
      if (st.fixes.length) {
        out += '<button type="button" class="sideview-btn" data-stack-action="clear" data-stack-key="clear">Clear my changes</button>';
      }
    }
    var r = st.reply;
    if (!r) return out;
    var tables = st.picked;
    var head = '<tr><th scope="col">Column</th>' + tables.map(function (t) { return '<th scope="col">' + escapeHtml(t) + '</th>'; }).join('') +
      '<th scope="col">Status</th></tr>';
    var rows = asArray(r.columns).map(function (c) {
      var name = String(c.name);
      var cells = asArray(c.table);
      var cellHtml = tables.map(function (t, i) {
        return '<td>' + escapeHtml(cells[i] === undefined || cells[i] === null ? '-' : cells[i]) + '</td>';
      }).join('');
      var status = asArray(c.status).map(function (s) { return '<li>' + escapeHtml(s) + '</li>'; }).join('');
      var extra = '';
      var targets = asArray(c.targets);
      if (targets.length > 1) {
        extra += '<label class="sideview-stack-fixfield">Type of ' + escapeHtml(name) + ' <select data-stack-cast="' + escapeHtml(name) +
          '" data-default="' + escapeHtml(targets[0]) + '" data-stack-key="' + escapeHtml(stackFixKey(name, 'cast')) + '">' +
          targets.map(function (t) {
            return '<option value="' + escapeHtml(t) + '"' + (t === c.target ? ' selected' : '') + '>' + escapeHtml(t) + '</option>';
          }).join('') + '</select></label>';
      }
      if (typeof c.near_miss_of === 'string' && c.near_miss_of) {
        extra += '<label class="sideview-stack-fixfield sideview-stack-check"><input type="checkbox" data-stack-rename="' + escapeHtml(name) +
          '" data-to="' + escapeHtml(c.near_miss_of) + '" data-stack-key="' + escapeHtml(stackFixKey(name, 'rename')) + '" /> Rename ' +
          escapeHtml(name) + ' to ' + escapeHtml(c.near_miss_of) + '</label>';
      }
      var seen = {};
      asArray(c.rename_from).forEach(function (from) {
        if (typeof from !== 'string' || !from || seen[from]) return;
        seen[from] = 1;
        extra += '<label class="sideview-stack-fixfield sideview-stack-check"><input type="checkbox" checked data-stack-rename="' + escapeHtml(from) +
          '" data-to="' + escapeHtml(name) + '" data-stack-key="' + escapeHtml(stackFixKey(from, 'rename')) + '" /> Rename ' +
          escapeHtml(from) + ' to ' + escapeHtml(name) + '</label>';
      });
      return '<tr><th scope="row">' + escapeHtml(name) + '</th>' + cellHtml + '<td>' +
        (status ? '<ul class="sideview-stack-status">' + status + '</ul>' : '') + extra + '</td></tr>';
    }).join('');
    out += '<div class="sideview-stack-scroll" role="region" aria-label="Stack column comparison" tabindex="0">' +
      '<table class="sideview-stack-table"><caption>Columns of the stack, in order</caption><thead>' + head + '</thead><tbody>' + rows + '</tbody></table></div>';
    var lines = asArray(r.text).map(function (t) { return '<li>' + escapeHtml(t) + '</li>'; }).join('');
    if (lines) out += '<ul class="sideview-stack-text">' + lines + '</ul>';
    if (r.code_preview) {
      out += '<div class="sideview-stack-code" role="region" aria-label="R code preview" tabindex="0"><pre>' +
        escapeHtml(asArray(r.code_preview).join('\n')) + '</pre></div>';
    }
    out += '<div class="sideview-builder-actions"><button type="button" class="sideview-btn sideview-btn-primary" data-stack-action="open" data-stack-key="open"' +
      (st.pending ? ' disabled' : '') + '>' + escapeHtml(r.open_label || 'Open stacked card') + '</button></div>';
    return out;
  };

  SideviewEngine.prototype.renderStackResult = function () {
    var pane = this.paneNode('stack');
    var box = pane && pane.querySelector('[data-stack-result]');
    if (!box) return;
    var st = this.stackState();
    var want = this._stackFocus || (box.contains(document.activeElement) ? this.stackFocusKey(pane) : null);
    // keep the wanted key until the reply has been drawn: the pending render has no controls
    if (!st.pending) this._stackFocus = null;
    box.innerHTML = this.stackResultHtml();
    var check = pane.querySelector('[data-stack-action="check"]');
    if (check) check.disabled = st.picked.length < 2;
    if (want) {
      var back = Array.prototype.filter.call(box.querySelectorAll('[data-stack-key]'), function (el) {
        return el.getAttribute('data-stack-key') === want;
      })[0];
      if (!back && !st.pending) back = pane.querySelector('[data-stack-action="check"]');
      if (back && !back.disabled) { try { back.focus({ preventScroll: true }); } catch (e) { back.focus(); } }
    }
  };

  // ---- Compare tab (D3): pick an old and a new version, check them by key in R, open the rows ----
  // State lives on the engine (this._compare), so a re-render, a tab switch or movePanes() keeps it.

  SideviewEngine.prototype.compareState = function () {
    return this._compare || (this._compare = { old: null, new: null, by: [], reply: null, latest: null, error: null, pending: false });
  };

  /** What an earlier reply said no longer holds: a new pick, or a card that left. */
  SideviewEngine.prototype.compareReset = function () {
    var st = this.compareState();
    st.reply = null;
    st.error = null;
    st.latest = null;
    st.pending = false;
  };

  SideviewEngine.prototype.compareCardNames = function () {
    return this.tableSchemas().map(function (t) { return t.name; });
  };

  /** The columns the two picked versions share, in the new version's order (the key can be any of them). */
  SideviewEngine.prototype.compareShared = function () {
    var st = this.compareState();
    if (!st.old || !st.new || st.old === st.new) return [];
    var cols = {};
    this.tableSchemas().forEach(function (t) { cols[t.name] = t.columns.map(function (c) { return c.name; }); });
    var o = cols[st.old] || [], n = cols[st.new] || [];
    return n.filter(function (c) { return o.indexOf(c) >= 0; });
  };

  SideviewEngine.prototype.compareReady = function () {
    var st = this.compareState();
    return !!st.old && !!st.new && st.old !== st.new;
  };

  /** A card came or went: a picked card that left is dropped and the reply with it; the picker follows the cards. */
  SideviewEngine.prototype.compareCardsChanged = function () {
    if (!this._compare) return;
    var st = this._compare;
    var names = this.compareCardNames();
    var lost = false;
    ['old', 'new'].forEach(function (side) {
      if (st[side] && names.indexOf(st[side]) < 0) { st[side] = null; lost = true; }
    });
    if (lost) { st.by = []; this.compareReset(); }
    var pane = this.paneNode('compare');
    if (pane && pane.querySelector('.sideview-compare') && this.compareStale(pane)) {
      var key = this.compareFocusKey(pane);
      this.renderCompareBuilder(pane);
      this.compareRestoreFocus(pane, key);
    }
  };

  SideviewEngine.prototype.compareStale = function (pane) {
    var b = pane.querySelector('.sideview-compare');
    var have = b ? b.getAttribute('data-cards') : null;
    return have === null || have !== JSON.stringify(this.compareCardNames());
  };

  /** The data-compare-key of the focused control inside the Compare pane, else null (focus is elsewhere). */
  SideviewEngine.prototype.compareFocusKey = function (pane) {
    var a = document.activeElement;
    if (!pane || !a || !pane.contains(a) || !a.getAttribute) return null;
    return a.getAttribute('data-compare-key');
  };

  /** Put focus back after a re-render; falls back to the Check button when the control is gone or disabled. */
  SideviewEngine.prototype.compareRestoreFocus = function (pane, key) {
    if (!key) return;
    var back = Array.prototype.filter.call(pane.querySelectorAll('[data-compare-key]'), function (el) {
      return el.getAttribute('data-compare-key') === key && !el.disabled;
    })[0] || pane.querySelector('[data-compare-action="check"]');
    if (back && !back.disabled) { try { back.focus({ preventScroll: true }); } catch (e) { back.focus(); } }
  };

  /** Ask R about two versions and a key (an empty key: R suggests one). Only the reply to the latest id is drawn. */
  SideviewEngine.prototype.requestCompareCheck = function (oldName, newName, by) {
    var st = this.compareState();
    by = asArray(by).map(String);
    // a short sequence id (R caps ids at 200 characters)
    this._compareSeq = (this._compareSeq || 0) + 1;
    var id = 'cp' + this._compareSeq + '_' + Date.now().toString(36);
    st.latest = id;
    st.pending = true;
    st.error = null;
    var msg = { id: id, old: String(oldName), new: String(newName) };
    if (by.length) msg.by = by;
    if (!this.send('compare_request', msg)) {
      st.pending = false;
      st.latest = null;
      this.showToast('The R session is not connected.', 'warning');
      this.renderCompareResult();
      return null;
    }
    this.renderCompareResult();
    return id;
  };

  /** A sideview_compare reply; one that is not for the latest request is ignored. */
  SideviewEngine.prototype.onCompare = function (data) {
    var st = this._compare;
    if (!st || !data || data.id === undefined || data.id === null || String(data.id) !== st.latest) return;
    st.pending = false;
    // R's key (suggested or echoed); a refusal that sends `by: []` empties it, other refusals keep the user's
    if (data.by !== undefined && data.by !== null) st.by = asArray(data.by).map(String);
    if (data.error) {
      st.reply = null;
      st.error = String(data.error);
      this.syncCompareKeys();
      this.renderCompareResult();
      this.announce(st.error, { assertive: true });
      return;
    }
    st.error = null;
    st.reply = data;
    this.syncCompareKeys();
    this.renderCompareResult();
    var lines = asArray(data.text).slice(0, 2).map(function (t) { return String(t).replace(/\s+/g, ' '); });
    if (lines.length) this.announce(lines.join('. '), { coalesce: 'compare-check' });
  };

  /** Open one of the three cards: D1's derive. R checks the key again at open. */
  SideviewEngine.prototype.compareOpen = function (which) {
    var st = this.compareState();
    var r = st.reply;
    if (!r || st.pending || !this.compareReady() || !/^(added|removed|changed)$/.test(which)) return false;
    var n = which === 'changed' ? r.changed_values : r[which];
    var open = r.open || {};
    return this.requestDerive({
      op: 'compare_' + which, inputs: [st.old, st.new], args: { by: asArray(r.by).map(String) },
      n: n, label: String(open[which] || ('Open ' + which))
    });
  };

  SideviewEngine.prototype.compareId = function (part) {
    return (typeof this.options.ns === 'string' ? this.options.ns : '') + 'sv-compare-' + part;
  };

  SideviewEngine.prototype.compareSelectHtml = function (side, label, names) {
    var st = this.compareState();
    var opts = '<option value=""' + (st[side] ? '' : ' selected') + '>Choose a table</option>' + names.map(function (n) {
      return '<option value="' + escapeHtml(n) + '"' + (st[side] === n ? ' selected' : '') + '>' + escapeHtml(n) + '</option>';
    }).join('');
    return '<label class="sideview-builder-field">' + label + ' <select data-compare-select="' + side + '" data-compare-key="select:' + side + '">' +
      opts + '</select></label>';
  };

  SideviewEngine.prototype.compareKeysHtml = function () {
    var st = this.compareState();
    if (!this.compareReady()) {
      return '<p class="sideview-builder-hint">Pick two different tables to choose the key columns.</p>';
    }
    var shared = this.compareShared();
    if (!shared.length) return '<p class="sideview-builder-hint">The two tables share no column, so there is no key.</p>';
    return '<ul class="sideview-compare-cols">' + shared.map(function (c) {
      return '<li class="sideview-compare-col"><label><input type="checkbox" data-compare-by="' + escapeHtml(c) + '" data-compare-key="by:' +
        escapeHtml(c) + '"' + (st.by.indexOf(c) >= 0 ? ' checked' : '') + ' /> <span>' + escapeHtml(c) + '</span></label></li>';
    }).join('') + '</ul>';
  };

  /** Tick the key boxes from the state (R's suggestion arrives with a reply) without redrawing them. */
  SideviewEngine.prototype.syncCompareKeys = function () {
    var pane = this.paneNode('compare');
    if (!pane) return;
    var st = this.compareState();
    Array.prototype.forEach.call(pane.querySelectorAll('[data-compare-by]'), function (c) {
      c.checked = st.by.indexOf(c.getAttribute('data-compare-by')) >= 0;
    });
  };

  SideviewEngine.prototype.renderCompareBuilder = function (pane) {
    var st = this.compareState();
    var names = this.compareCardNames();
    ['old', 'new'].forEach(function (side) { if (st[side] && names.indexOf(st[side]) < 0) st[side] = null; });
    if (names.length < 2) {
      pane.innerHTML = '<p class="sideview-drawer-desc">Add at least two tables to the canvas to compare them.</p>';
      return;
    }
    pane.innerHTML = '<div class="sideview-builder sideview-compare" data-builder="compare" data-cards="' +
      escapeHtml(JSON.stringify(names)) + '">' +
      '<div class="sideview-compare-pick">' + this.compareSelectHtml('old', 'Old version', names) +
      this.compareSelectHtml('new', 'New version', names) + '</div>' +
      '<fieldset class="sideview-compare-keys"><legend>Key columns</legend>' + this.compareKeysHtml() + '</fieldset>' +
      '<div class="sideview-builder-actions sideview-compare-actions"><button type="button" class="sideview-btn sideview-btn-primary" ' +
      'data-compare-action="check" data-compare-key="check"' + (this.compareReady() ? '' : ' disabled') + '>Check</button></div>' +
      '<div class="sideview-compare-result" data-compare-result></div></div>';
    this.wireComparePane(pane);
    this.renderCompareResult();
  };

  SideviewEngine.prototype.wireComparePane = function (pane) {
    if (pane._svCompareWired) return;
    pane._svCompareWired = true;
    var self = this;
    pane.addEventListener('change', function (e) {
      var t = e.target;
      if (!t || !t.getAttribute) return;
      var st = self.compareState();
      if (t.hasAttribute('data-compare-select')) {
        // another pick: R suggests a key again at the next check
        st[t.getAttribute('data-compare-select') === 'old' ? 'old' : 'new'] = t.value || null;
        st.by = [];
        self.compareReset();
        var key = self.compareFocusKey(pane);
        self.renderCompareBuilder(pane);
        self.compareRestoreFocus(pane, key);
        return;
      }
      if (t.hasAttribute('data-compare-by')) {
        st.by = Array.prototype.filter.call(pane.querySelectorAll('[data-compare-by]'), function (c) { return c.checked; })
          .map(function (c) { return c.getAttribute('data-compare-by'); });
        if (!st.by.length) {
          // nothing ticked: no request (R would suggest a key and tick it again)
          self.compareReset();
          st.error = 'Pick the key columns.';
          self.renderCompareResult();
          return;
        }
        self._compareFocus = t.getAttribute('data-compare-key');
        self.requestCompareCheck(st.old, st.new, st.by);
      }
    });
    pane.addEventListener('click', function (e) {
      var btn = e.target && e.target.closest ? e.target.closest('[data-compare-action],[data-compare-open]') : null;
      if (!btn || btn.disabled) return;
      var st = self.compareState();
      if (btn.getAttribute('data-compare-action') === 'check') {
        if (!self.compareReady()) return;
        self._compareFocus = btn.getAttribute('data-compare-key');
        self.requestCompareCheck(st.old, st.new, st.by);
      } else if (btn.hasAttribute('data-compare-open')) {
        self.compareOpen(btn.getAttribute('data-compare-open'));
      }
    });
  };

  SideviewEngine.prototype.compareResultHtml = function () {
    var st = this.compareState();
    var out = '';
    if (st.pending) out += '<p class="sideview-builder-hint" role="status">Comparing the two versions in R.</p>';
    if (st.error) out += '<p class="sideview-compare-error" role="alert">' + escapeHtml(st.error) + '</p>';
    var r = st.reply;
    if (!r) return out;
    var lines = asArray(r.text).map(function (t) { return '<li>' + escapeHtml(t) + '</li>'; }).join('');
    if (lines) out += '<ul class="sideview-compare-text">' + lines + '</ul>';
    var per = r.per_column && typeof r.per_column === 'object' ? r.per_column : {};
    var cols = Object.keys(per);
    if (cols.length) {
      out += '<div class="sideview-compare-scroll" role="region" aria-label="Changed values by column" tabindex="0">' +
        '<table class="sideview-compare-table"><caption>Changed values by column</caption><thead><tr><th scope="col">Column</th>' +
        '<th scope="col">Changed rows</th></tr></thead><tbody>' + cols.map(function (c) {
          return '<tr><th scope="row">' + escapeHtml(c) + '</th><td>' + escapeHtml(per[c]) + '</td></tr>';
        }).join('') + '</tbody></table></div>';
    }
    var open = r.open || {};
    var counts = { added: r.added, removed: r.removed, changed: r.changed_values };
    out += '<div class="sideview-compare-offers" role="group" aria-label="Open the rows behind these counts as a card">' +
      ['added', 'removed', 'changed'].map(function (w) {
        var zero = !(Number(counts[w]) > 0);
        return '<button type="button" class="sideview-btn sideview-btn-primary" data-compare-open="' + w + '" data-compare-key="open:' + w + '"' +
          (zero || st.pending ? ' disabled' : '') + '>' + escapeHtml(open[w] || ('Open ' + w)) + '</button>';
      }).join('') + '</div>';
    var code = r.code_preview || {};
    var heads = { added: 'Added rows', removed: 'Removed rows', changed: 'Changed values' };
    var blocks = ['added', 'removed', 'changed'].filter(function (w) { return code[w]; }).map(function (w) {
      return '<div class="sideview-compare-code" role="region" aria-label="R code for ' + heads[w].toLowerCase() + '" tabindex="0">' +
        '<pre>' + escapeHtml(asArray(code[w]).join('\n')) + '</pre></div>';
    }).join('');
    if (blocks) out += '<details class="sideview-compare-details"><summary>R code preview</summary>' + blocks + '</details>';
    return out;
  };

  SideviewEngine.prototype.renderCompareResult = function () {
    var pane = this.paneNode('compare');
    var box = pane && pane.querySelector('[data-compare-result]');
    if (!box) return;
    var st = this.compareState();
    var want = this._compareFocus || (box.contains(document.activeElement) ? this.compareFocusKey(pane) : null);
    // keep the wanted key until the reply has been drawn: the pending render has no controls
    if (!st.pending) this._compareFocus = null;
    box.innerHTML = this.compareResultHtml();
    if (want && !st.pending) this.compareRestoreFocus(pane, want);
  };


  function fieldValue(root, name) {
    var el = root.querySelector('[data-field="' + name + '"]');
    return el ? String(el.value || '').trim() : '';
  }

  // Parse "old = new" lines; quotes around either side are optional.
  function parseRecodeMap(text) {
    var unq = function (v) { return v.trim().replace(/^(["'])(.*)\1$/, '$2'); };
    return String(text || '').split(/\r?\n/).map(function (line) {
      var i = line.indexOf('=');
      if (i < 0) return null;
      var from = unq(line.slice(0, i));
      var to = unq(line.slice(i + 1));
      return from === '' ? null : { from: from, to: to };
    }).filter(Boolean);
  }

  SideviewEngine.prototype.submitBuilder = function (builder) {
    var self = this;
    var P = global.SideviewPipeline;
    var kind = builder.dataset.builder;
    var table = fieldValue(builder, 'table');
    var schema = this.tableSchemas().filter(function (t) { return t.name === table; })[0];
    var typeOf = function (col) { return schemaType(schema, col); };
    var rows = Array.prototype.slice.call(builder.querySelectorAll('.sideview-builder-row'));
    var step = null;
    var problem = '';
    if (kind === 'filter') {
      var unread = null;
      var parts = rows.map(function (r) {
        var col = fieldValue(r, 'col');
        var op = fieldValue(r, 'op');
        var val = fieldValue(r, 'val');
        if (!col || (val === '' && op !== 'is_na' && op !== 'not_na')) return null;
        var t = typeOf(col);
        var numeric = t ? !!P.NUMERIC_TYPES[t] : P.literal(val, true) !== P.str(val);
        var part = { col: col, op: op, val: val, numeric: numeric, type: t };
        if (isUnaryOp(op)) {
          var more = missingFields(r);
          if (!more.read(part, P.missingKind(t)) && !unread) unread = more.sentinels;
        }
        return part;
      }).filter(Boolean);
      // values that cannot be read: said next to their box, and nothing is added
      if (unread) { unread.focus(); return null; }
      var lazyKind = self.tableLazyKind(table);
      var conds = parts.map(function (c) {
        return isUnaryOp(c.op) ? P.headerCondition(c.col, c.op, c.val, c.numeric, lazyKind, c.type, c)
          : P.condition(c.col, c.op, c.val, c.numeric, lazyKind);
      });
      if (!conds.length) problem = 'Enter a value for at least one condition.';
      else {
        step = {
          kind: 'filter', table: table, conds: conds, combine: fieldValue(builder, 'combine'),
          // these are rewritten for the chain's engine when the code is composed
          specs: parts.map(function (c) { return /^(contains|is_na|not_na)$/.test(c.op) ? c : null; }),
          condCols: parts.map(function (c) { return c.col; })
        };
      }
    } else if (kind === 'arrange') {
      var cols = rows.map(function (r) {
        return { col: fieldValue(r, 'col'), desc: fieldValue(r, 'dir') === 'desc' };
      }).filter(function (c) { return c.col; });
      if (!cols.length) problem = 'Pick at least one column.';
      else step = { kind: 'arrange', key: arrangeKey(table), table: table, cols: cols };
    } else if (kind === 'mutate') {
      var name = fieldValue(builder, 'name');
      var expr = fieldValue(builder, 'expr');
      if (!name || !expr) problem = 'Enter a column name and an R expression.';
      else step = { kind: 'mutate', table: table, name: name, expr: expr };
    } else if (kind === 'recode') {
      var rcol = fieldValue(builder, 'col');
      var map = parseRecodeMap(fieldValue(builder, 'map'));
      if (!rcol || !map.length) problem = 'Pick a column and enter at least one "old = new" line.';
      else step = { kind: 'recode', table: table, col: rcol, map: map, numeric: !!P.NUMERIC_TYPES[typeOf(rcol)] };
    } else if (kind === 'summarise') {
      var groupSel = builder.querySelector('[data-field="groups"]');
      var groups = groupSel && groupSel.options
        ? Array.prototype.filter.call(groupSel.options, function (o) { return o.selected; }).map(function (o) { return o.value; })
        : [];
      var aggs = rows.map(function (r) {
        return { fn: fieldValue(r, 'fn'), col: fieldValue(r, 'col'), name: fieldValue(r, 'name') };
      });
      step = { kind: 'summarise', table: table, groups: groups, aggs: aggs };
    }
    if (problem) {
      this.showToast(problem, 'warning');
      return null;
    }
    if (!step) return null;
    this.builderTable = table;
    this.pipeline.add(step, kind);
    this.showToast('Added ' + kind + ' step to the pipeline', 'success');
    this.activateDrawerTab('pipeline');
    return step;
  };

  // With several widgets on one page, keyboard undo goes to the one last used.
  var lastActiveEngine = null;

  SideviewEngine.prototype.initPipelineListeners = function () {
    var self = this;
    this.container.addEventListener('mousedown', function () { lastActiveEngine = self; });
    this.container.addEventListener('focusin', function () { lastActiveEngine = self; });
    // Ctrl/Cmd+Enter inside a builder tab adds its step.
    this.container.addEventListener('keydown', function (e) {
      if (e.key !== 'Enter' || !(e.ctrlKey || e.metaKey)) return;
      // ... and inside an open date-rule row it applies the rule
      if (e.target && e.target.closest && e.target.closest('.sideview-rule-row')) {
        e.preventDefault();
        self.applyRule();
        return;
      }
      var builder = e.target && e.target.closest ? e.target.closest('.sideview-builder') : null;
      var submit = builder ? builder.querySelector('[data-builder-action="submit"]') : null;
      if (!submit) return;
      e.preventDefault();
      submit.click();
    });
    this.container.addEventListener('click', function (e) {
      if (e.target.closest('.sideview-rule-apply')) { self.applyRule(); return; }
      if (e.target.closest('.sideview-rule-cancel')) { self.closeRuleRow(); return; }
      var deriveBtn = e.target.closest('[data-action="derive-open"]');
      if (deriveBtn) {
        var offer = self._deriveOffers[deriveBtn.getAttribute('data-offer-id')];
        if (offer) self.requestDerive(offer);
        return;
      }
      var naBtn = e.target.closest('[data-action="na-never"]');
      if (naBtn) { self.toggleNaNever(naBtn.getAttribute('data-step-id')); return; }
      var suppRefresh = e.target.closest('[data-supp-refresh]');
      if (suppRefresh) { self.refreshSuppStep(suppRefresh.dataset.suppRefresh); return; }
      var colsBtn = e.target.closest('[data-cols-action]');
      if (colsBtn) {
        var colsRoot = colsBtn.closest('.sideview-cols-row');
        var colsId = colsRoot && colsRoot.dataset ? colsRoot.dataset.stepId : null;
        if (colsId) self.setColsAll(colsId, colsBtn.dataset.colsAction === 'all');
        return;
      }
      var stepBtn = e.target.closest('[data-step-action]');
      if (stepBtn) {
        var li = stepBtn.closest('[data-step-id]');
        var id = li ? li.dataset.stepId : null;
        var act = stepBtn.dataset.stepAction;
        if (id && act === 'up') self.pipeline.move(id, -1);
        else if (id && act === 'down') self.pipeline.move(id, 1);
        else if (id && act === 'delete') self.pipeline.remove(id);
        else if (id && act === 'diag') self.showJoinCheck(id);
        else if (id && act === 'supp-diag') self.showSuppCheck(id);
        else if (id && act === 'supp-refresh') self.refreshSuppStep(id);
        else if (id && act === 'rule') self.toggleRuleRow(id);
        else if (id && act === 'cols') self.toggleColsRow(id);
        return;
      }
      var bBtn = e.target.closest('[data-builder-action]');
      if (!bBtn) return;
      var builder = bBtn.closest('.sideview-builder');
      if (!builder) return;
      var bAct = bBtn.dataset.builderAction;
      if (bAct === 'submit') {
        self.submitBuilder(builder);
      } else if (bAct === 'add-row') {
        var rowsEl = builder.querySelector('.sideview-builder-rows');
        var schema = self.tableSchemas().filter(function (t) {
          return t.name === fieldValue(builder, 'table');
        })[0];
        if (rowsEl && schema) rowsEl.insertAdjacentHTML('beforeend', self.builderRow(builder.dataset.builder, schema.columns));
      } else if (bAct === 'remove-row') {
        var row = bBtn.closest('.sideview-builder-row');
        if (row && builder.querySelectorAll('.sideview-builder-row').length > 1) row.remove();
      } else if (bAct === 'insert-col') {
        var ta = builder.querySelector('[data-field="expr"]');
        if (!ta) return;
        var txt = global.SideviewPipeline.ident(bBtn.dataset.col);
        var start = typeof ta.selectionStart === 'number' ? ta.selectionStart : ta.value.length;
        var end = typeof ta.selectionEnd === 'number' ? ta.selectionEnd : start;
        ta.value = ta.value.slice(0, start) + txt + ta.value.slice(end);
        if (ta.focus) ta.focus();
        if (ta.setSelectionRange) ta.setSelectionRange(start + txt.length, start + txt.length);
      }
    });

    this.container.addEventListener('change', function (e) {
      var t = e.target;
      if (!t || !t.classList) return;
      var li = t.closest ? t.closest('[data-step-id]') : null;
      if (self.onRuleControl(t)) return;
      if (t.classList.contains('sideview-cols-box')) {
        var boxRoot = t.closest ? t.closest('.sideview-cols-row') : null;
        var boxId = boxRoot && boxRoot.dataset ? boxRoot.dataset.stepId : null;
        if (boxId) self.setColsBox(boxId, t.dataset.col, !!t.checked);
        return;
      }
      if (t.classList.contains('sideview-step-strict') && li) {
        self.pipeline.setJoinStrict(li.dataset.stepId, !!t.checked);
      } else if (t.classList.contains('sideview-step-toggle') && li) {
        self.pipeline.update(li.dataset.stepId, { enabled: !!t.checked });
      } else if (t.classList.contains('sideview-step-jointype') && li) {
        self.pipeline.update(li.dataset.stepId, { type: t.value });
      } else if (t.classList.contains('sideview-pipe-select')) {
        self.pipeline.setPipe(t.value);
      } else if (t.classList.contains('sideview-code-select')) {
        self.pipeline.setStyle(t.value);
      } else if (t.dataset && t.dataset.inspect) {
        var pick = t.closest('.sideview-inspector');
        var tSel = pick && pick.querySelector('[data-inspect="table"]');
        var cSel = pick && pick.querySelector('[data-inspect="column"]');
        if (t.dataset.inspect === 'table') self.inspectTarget = { table: t.value, column: null };
        else self.inspectTarget = { table: tSel ? tSel.value : '', column: cSel ? cSel.value : '' };
        self.renderInspector();
      } else if (t.dataset && t.dataset.field === 'table') {
        var builder = t.closest('.sideview-builder');
        if (builder) self.renderBuilder(builder.dataset.builder, t.value);
      } else if (t.dataset && (t.dataset.field === 'col' || t.dataset.field === 'op')) {
        var cond = t.closest('[data-builder="filter"] .sideview-builder-row');
        if (cond) self.refreshFilterRow(cond);
      }
    });

    // typing in a number box of the rule row checks it as you go (the change event waits for blur)
    this.container.addEventListener('input', function (e) {
      var t = e.target;
      if (t && t.classList && (t.classList.contains('sideview-rule-from') || t.classList.contains('sideview-rule-to'))) {
        self.onRuleControl(t);
      }
      var more = t && t.closest ? t.closest('.sideview-builder-missing') : null;
      if (more) missingFields(more).showError('');
    });

    // Ctrl/Cmd+Z undoes and Ctrl+Y / Ctrl+Shift+Z redoes pipeline changes,
    // except while typing in a field (the browser's own text undo wins there).
    this.listenGlobal(document, 'keydown', function (e) {
      if (!(e.ctrlKey || e.metaKey) || e.altKey) return;
      var k = String(e.key || '').toLowerCase();
      if (k !== 'z' && k !== 'y') return;
      var tgt = e.target;
      if (lastActiveEngine && lastActiveEngine !== self) return;
      var tag = tgt && tgt.tagName ? tgt.tagName.toLowerCase() : '';
      if (tag === 'input' || tag === 'textarea' || tag === 'select' || (tgt && tgt.isContentEditable)) return;
      if (k === 'y' || e.shiftKey) self.redoPipeline();
      else self.undoPipeline();
      if (e.preventDefault) e.preventDefault();
    });
  };
  /**
   * Interactive Column Sorting (Asc -> Desc -> Reset)
   */
  SideviewEngine.prototype.sortColumn = function (cardEl, colName, colIndex, btn) {
    var self = this;
    var table = cardEl.querySelector('.sideview-table');
    if (!table) return;
    var tbody = table.querySelector('tbody');
    if (!tbody) return;

    var th = table.querySelectorAll('thead th')[colIndex];
    if (!th) return;

    var currentState = th.dataset.sortState || 'none';
    var nextState = 'asc';
    if (currentState === 'asc') nextState = 'desc';
    else if (currentState === 'desc') nextState = 'none';

    // Reset sort indicators on all headers in this table
    table.querySelectorAll('thead th').forEach(function (otherTh) {
      otherTh.dataset.sortState = 'none';
      var sBtn = otherTh.querySelector('.sideview-sort-btn');
      if (sBtn) {
        setIcon(sBtn, 'sort');
        sBtn.classList.remove('active');
      }
    });

    th.dataset.sortState = nextState;

    if (table._virtualTable) {
      table._virtualTable.sort(colIndex, colName, nextState);
      if (nextState === 'none') {
        setIcon(btn, 'sort');
        btn.classList.remove('active');
        self.recordSort(cardEl.dataset.cardName || 'df', colName, 'none');
        self.showToast('Reset column sort order on ' + colName, 'info');
      } else {
        btn.classList.add('active');
        setIcon(btn, nextState === 'asc' ? 'sortAsc' : 'sortDesc');

        var cardName = cardEl.dataset.cardName || 'df';
        var arrangeCode = self.recordSort(cardName, colName, nextState);
        self.showToast('Sorted ' + colName + ' (' + (nextState === 'asc' ? 'ascending' : 'descending') + ')', 'success');

        self.send('column_sorted', {
          table: cardName,
          column: colName,
          direction: nextState,
          code: arrangeCode
        });
      }
      self.listHook('renderTable', cardEl.dataset.cardName || 'df');
    } else {
      // Fallback for non-virtualized table
      var rows = Array.from(tbody.querySelectorAll('tr'));
      rows.forEach(function (r, idx) {
        if (!r.dataset.rowIndex) r.dataset.rowIndex = idx;
      });

      if (nextState === 'none') {
        rows.sort(function (a, b) {
          return parseInt(a.dataset.rowIndex, 10) - parseInt(b.dataset.rowIndex, 10);
        });
        setIcon(btn, 'sort');
        btn.classList.remove('active');
        self.recordSort(cardEl.dataset.cardName || 'df', colName, 'none');
        self.showToast('Reset column sort order on ' + colName, 'info');
      } else {
        btn.classList.add('active');
        setIcon(btn, nextState === 'asc' ? 'sortAsc' : 'sortDesc');

        var sortValues = rows.map(function (tr) { return domCellValue(tr.cells[colIndex]); });
        rows = global.SideviewPipeline.sortRows(sortValues, nextState, compareCellText)
          .map(function (i) { return rows[i]; });

        var cardNameFallback = cardEl.dataset.cardName || 'df';
        var arrangeCodeFallback = self.recordSort(cardNameFallback, colName, nextState);
        self.showToast('Sorted ' + colName + ' (' + (nextState === 'asc' ? 'ascending' : 'descending') + ')', 'success');

        self.send('column_sorted', {
          table: cardNameFallback,
          column: colName,
          direction: nextState,
          code: arrangeCodeFallback
        });
      }
      rows.forEach(function (r) { tbody.appendChild(r); });
    }

    self.updateConnectors();
  };

  /**
   * Interactive Column Filter Popover
   *
   * The popover lives in the container's untransformed overlay layer and is
   * re-anchored to its button on pan, zoom, scroll and resize. Operators follow
   * the column type, and the generated code mirrors sv_filter_condition() in R.
   */
  var NUMERIC_COL_TYPES = { numeric: 1, integer: 1, double: 1, dbl: 1, int: 1, num: 1 };
  var TEXT_COL_TYPES = { character: 1, factor: 1, logical: 1, chr: 1, fct: 1, lgl: 1 };
  // ids of the popovers' error lines, unique on the page
  var filterErrorCount = 0;

  function isUnaryOp(op) { return op === 'is_na' || op === 'not_na'; }

  /** A card that is replaced or removed takes its menu with it. */
  SideviewEngine.prototype.closeCardMenu = function (cardName) {
    if (this._activePopover && this._activePopover._cardName === cardName) this.closeActivePopover();
  };

  SideviewEngine.prototype.closeActivePopover = function () {
    var pop = this._activePopover;
    if (pop && pop._closePopover) {
      pop._closePopover();
      return true;
    }
    return false;
  };

  SideviewEngine.prototype.activePopoverReposition = function () {
    var pop = this._activePopover;
    if (pop && pop._reposition) pop._reposition();
  };

  SideviewEngine.prototype.openFilterPopover = function (cardEl, colName, colIndex, btn) {
    var self = this;
    var existing = this._activePopover || document.querySelector('.sideview-filter-popover');
    if (existing) {
      var isSame = existing._sourceBtn === btn;
      if (existing._closePopover) existing._closePopover();
      else existing.remove();
      if (isSame) return;
    }

    var cardName = cardEl.dataset.cardName || 'df';
    var table = cardEl.querySelector('.sideview-table');
    var vt = table ? table._virtualTable : null;
    var th = btn.closest ? btn.closest('th') : null;
    var colType = (th && th.dataset && th.dataset.colType) ||
                  (vt && vt.colTypes ? vt.colTypes[colName] : '') || '';
    // what the filter goes by; the popover still names the class
    var filterType = vt ? vt.filterType(colName) : colType;
    var typeKnown = filterType !== '';
    var isTextCol = !!TEXT_COL_TYPES[filterType];
    var isNumericCol = !!NUMERIC_COL_TYPES[filterType];

    var popover = document.createElement('div');
    popover.className = 'sideview-filter-popover';
    popover._sourceBtn = btn;
    popover._sideviewOwner = this;
    popover.setAttribute('role', 'dialog');
    popover.setAttribute('aria-label', 'Filter ' + colName);

    var onDocMouseDown = function (evt) {
      var t = evt.target;
      var inside = popover.contains ? popover.contains(t) : false;
      var onBtn = t === btn || (btn.contains ? btn.contains(t) : false);
      if (!inside && !onBtn) closePopover();
    };
    var listenTimer = setTimeout(function () {
      document.addEventListener('mousedown', onDocMouseDown, true);
    }, 10);

    function closePopover() {
      clearTimeout(listenTimer);
      document.removeEventListener('mousedown', onDocMouseDown, true);
      if (popover.parentNode) popover.remove();
      if (self._activePopover === popover) self._activePopover = null;
    }
    popover._closePopover = closePopover;

    var ops = [
      ['contains', 'contains'],
      ['equals', 'equals (==)'],
      ['not_equals', 'not equals (!=)'],
      ['gt', 'greater than (&gt;)'],
      ['gte', 'greater or equal (&gt;=)'],
      ['lt', 'less than (&lt;)'],
      ['lte', 'less or equal (&lt;=)'],
      ['is_na', 'is missing'],
      ['not_na', 'is not missing']
    ];
    // Text columns only offer text comparisons; unknown types keep everything.
    if (isTextCol) ops = ops.slice(0, 3).concat(ops.slice(-2));
    // what "is missing" can count as missing too
    var kind = global.SideviewPipeline.missingKind(filterType);
    var errorId = 'sv-filter-error-' + (++filterErrorCount);
    var defaultOp = isTextCol || !typeKnown ? 'contains' : 'equals';

    popover.innerHTML = [
      '<div class="sideview-filter-popover-header">',
      '  <span>Filter: ' + escapeHtml(colName) + (colType ? ' <small>(' + escapeHtml(colType) + ')</small>' : '') + '</span>',
      '  <button class="sideview-icon-btn sideview-filter-close" title="Close" aria-label="Close filter">' + icon('close') + '</button>',
      '</div>',
      '<select class="sideview-filter-select" aria-label="Operator">',
      ops.map(function (o) {
        return '  <option value="' + o[0] + '"' + (o[0] === defaultOp ? ' selected' : '') + '>' + o[1] + '</option>';
      }).join(''),
      '</select>',
      '<input type="text" class="sideview-filter-input" placeholder="Value (case-sensitive)" aria-label="Filter value" />',
      missingFieldsHtml(kind, errorId),
      '<div class="sideview-filter-actions">',
      '  <button class="sideview-filter-clear">Clear</button>',
      '  <button class="sideview-filter-apply">Apply</button>',
      '</div>'
    ].join('');

    var host = this.overlay || this.container;
    host.appendChild(popover);
    this._activePopover = popover;

    function reposition() {
      if (!popover.parentNode) return;
      // A button scrolled or minimized out of view closes the popover.
      var cardHidden = cardEl.classList.contains('is-minimized');
      var btnRect = btn.getBoundingClientRect();
      var hostRect = host.getBoundingClientRect();
      if (cardHidden || (btnRect.width === 0 && btnRect.height === 0 && btn.offsetParent === null)) {
        closePopover();
        return;
      }
      var hostW = host.clientWidth || hostRect.width || (typeof window !== 'undefined' ? window.innerWidth : 800);
      var hostH = host.clientHeight || hostRect.height || (typeof window !== 'undefined' ? window.innerHeight : 600);
      // the toolbar and the AI bar lie over the overlay: stay between them
      var ceil = 8;
      var tools = self.container.querySelector('.sideview-toolbar');
      var toolsRect = tools && tools.getBoundingClientRect();
      if (toolsRect && toolsRect.height) ceil = Math.max(ceil, toolsRect.bottom - hostRect.top + 8);
      var floor = hostH - 8;
      var bar = self.container.querySelector('.sideview-ai-bar');
      var barRect = bar && bar.getBoundingClientRect();
      if (barRect && barRect.height) floor = Math.min(floor, barRect.top - hostRect.top - 8);
      popover.style.maxHeight = (floor - ceil) + 'px';
      var popW = popover.offsetWidth || 240;
      var popH = popover.offsetHeight || 170;
      var left = btnRect.left - hostRect.left - 80;
      var top = btnRect.bottom - hostRect.top + 6;
      if (top + popH > floor) top = btnRect.top - hostRect.top - popH - 6;
      left = Math.max(8, Math.min(hostW - popW - 8, left));
      top = Math.max(ceil, Math.min(floor - popH, top));
      popover.style.left = left + 'px';
      popover.style.top = top + 'px';
    }
    popover._reposition = reposition;
    reposition();

    var select = popover.querySelector('.sideview-filter-select');
    var input = popover.querySelector('.sideview-filter-input');
    var more = missingFields(popover);
    var sentinels = more.sentinels;
    if (vt && vt.currentFilter && vt.currentFilter.colName === colName) {
      var saved = vt.currentFilter;
      select.value = saved.operator;
      input.value = saved.value;
      more.fill(saved);
    }

    // "is missing" / "is not missing" take no value, but options of their own
    function showFields() {
      var unary = isUnaryOp(select.value);
      input.hidden = unary;
      more.show(unary ? kind : null);
      reposition();
    }
    showFields();
    select.addEventListener('change', showFields);
    if (sentinels) sentinels.addEventListener('input', function () { more.showError(''); });
    (isUnaryOp(select.value) ? select : input).focus();

    popover.querySelector('.sideview-filter-close').addEventListener('click', function () {
      closePopover();
    });

    popover.querySelector('.sideview-filter-clear').addEventListener('click', function () {
      closePopover();
      self.clearHeaderFilter(cardName, cardEl);
      self.showToast('Cleared filter on ' + colName, 'info');
    });

    function applyFilter() {
      var spec = { col: colName, op: select.value, val: input.value.trim() };
      if (isUnaryOp(spec.op)) {
        spec.val = '';
        if (!more.read(spec, kind)) {
          reposition();
          sentinels.focus();
          return;
        }
      } else if (!spec.val) {
        closePopover();
        return;
      }
      if (!table) return;
      self.applyHeaderFilter(cardName, spec, { cardEl: cardEl, btn: btn });
      closePopover();
      self.updateConnectors();
    }

    popover.querySelector('.sideview-filter-apply').addEventListener('click', applyFilter);
    popover.addEventListener('keydown', function (e) {
      if (e.key === 'Enter' && e.target.tagName === 'INPUT') { e.preventDefault(); applyFilter(); }
      else if (e.key === 'Escape') { e.stopPropagation(); closePopover(); }
    });
  };

  /**
   * Set a card's one header filter: show its rows, put the step in the pipeline (replacing the
   * card's earlier one) and send `column_filtered`. `spec` is {col, op, val, blank?, inf?,
   * sentinels?}. `at` ({cardEl, btn}) is for the popover, which already has them. Returns false,
   * with nothing changed, when the card or column is not there or the spec cannot be applied.
   */
  SideviewEngine.prototype.applyHeaderFilter = function (cardName, spec, at) {
    var self = this;
    var cardEl = (at && at.cardEl) || this.cardElByName(cardName);
    var table = cardEl && cardEl.querySelector('.sideview-table');
    var op = spec.op;
    // a table filter (row-filter preset) has no column, button or option
    var whole = global.SideviewPipeline.isTableOp(op);
    var btn = !whole && at ? at.btn : null;
    if (table && !btn && !whole) btn = table.querySelector('thead .sideview-filter-btn[data-col-name="' + cssEscape(spec.col) + '"]');
    var th = btn && btn.closest('th');
    if (!table || (whole ? !table._virtualTable : !th)) return false;
    if (whole && Object.keys(spec).some(function (k) {
      return k !== 'op' && spec[k] !== undefined && spec[k] !== null && spec[k] !== '';
    })) return false;

    var tv = table._virtualTable;
    var colName = whole ? null : spec.col;
    var colIndex = whole ? -1 : th.cellIndex;
    var unary = whole || isUnaryOp(op);
    var val = unary ? '' : String(spec.val === null || spec.val === undefined ? '' : spec.val);
    // what the filter goes by (the class name, or "numeric")
    var filterType = whole ? '' : tv ? tv.filterType(colName) : (th.dataset && th.dataset.colType) || '';
    var typeKnown = filterType !== '';
    var isNumericCol = !!NUMERIC_COL_TYPES[filterType];
    var kind = global.SideviewPipeline.missingKind(filterType);
    var opts = {};
    if (unary && !whole) {
      // R refuses an option the column cannot take
      missingOptions(opts, { blank: kind === 'text' && spec.blank, inf: kind === 'number' && spec.inf,
        sentinels: spec.sentinels });
      if (global.SideviewPipeline.filterSentinels(opts.sentinels, kind === 'number').error) return false;
    } else if (!unary && !val) {
      return false;
    }

    var totalRowsCount = 0;
    var matchedCount = 0;

    if (tv) {
      totalRowsCount = tv.remote ? tv.remote.total : tv.totalRows;
      matchedCount = tv.filter(colIndex, colName, op, val, opts);
    } else {
      var rows = table.querySelectorAll('tbody tr');
      totalRowsCount = rows.length;
      var cells = Array.prototype.map.call(rows, function (tr) { return domCellValue(tr.cells[colIndex]); });
      var hits = {};
      global.SideviewPipeline.filterRows({ x: cells }, { x: filterType }, missingOptions({ col: 'x', op: op, val: val }, opts))
        .forEach(function (row) { hits[row] = true; });
      rows.forEach(function (tr, i) {
        if (hits[i]) {
          tr.classList.remove('sideview-row-filtered');
          matchedCount++;
        } else {
          tr.classList.add('sideview-row-filtered');
        }
      });
    }

    if (btn) btn.classList.add('active');

    var numericForCode = typeKnown ? isNumericCol : !unary && !isNaN(Number(val));
    var lazyKind = self.tableLazyKind(cardName);
    var grouped = whole ? self.pipeline.groupsOf(cardName) : [];
    var groupCols = whole ? tv.colNames.filter(function (c) { return grouped.indexOf(tv.sourceColName(c)) >= 0; }) : [];
    var condExpr = whole
      ? global.SideviewPipeline.rowFilterCondition(op, groupCols.length && lazyKind !== 'arrow' ? tv.colNames : null,
          tv.colNames.filter(function (c) {
            return global.SideviewPipeline.missingKind(tv.filterType(c)) === 'number';
          }), lazyKind, null, groupCols)
      : global.SideviewPipeline.headerCondition(colName, op, val, numericForCode, lazyKind, filterType, opts);

    // The preview holds one header filter per table, and so does the pipeline.
    cardEl.querySelectorAll('.sideview-filter-btn.active').forEach(function (b) {
      if (b !== btn) b.classList.remove('active');
    });
    self.pipeline.add({
      kind: 'filter', key: headerFilterKey(cardName), table: cardName,
      conds: [condExpr], source: 'header',
      specs: [whole ? { op: op, header: true }
        : missingOptions({ col: colName, op: op, val: val, numeric: numericForCode, type: filterType, header: true }, opts)],
      condCols: whole ? [] : [colName]
    }, 'filter');
    var filterCode = self.generatedCode;
    // Server-paged tables report their count when the first block arrives.
    if (matchedCount !== null) {
      var what = whole ? global.SideviewPipeline.sayFilter({ op: op }) : colName;
      self.showToast('Filtered ' + what + ' (' + matchedCount + '/' + totalRowsCount + ' rows)', 'success');
    }

    var sent = { table: cardName, column: colName, operator: op, value: val, condition: condExpr, code: filterCode };
    if (whole) delete sent.column;
    self.send('column_filtered', missingOptions(sent, opts));
    self.listHook('renderTable', cardName);
    self.updateConnectors();
    return true;
  };

  /** Take the table's one header filter (a column's or a row-filter preset) off, with its step. */
  SideviewEngine.prototype.clearHeaderFilter = function (cardName, cardEl) {
    cardEl = cardEl || this.cardElByName(cardName);
    var table = cardEl && cardEl.querySelector('.sideview-table');
    if (table) {
      if (table._virtualTable) {
        table._virtualTable.clearFilter();
      } else {
        table.querySelectorAll('tbody tr').forEach(function (tr) {
          tr.classList.remove('sideview-row-filtered');
        });
      }
    }
    if (cardEl) {
      cardEl.querySelectorAll('.sideview-filter-btn.active').forEach(function (b) { b.classList.remove('active'); });
    }
    this.pipeline.removeKey(headerFilterKey(cardName), 'filter');
    this.listHook('renderTable', cardName);
    this.updateConnectors();
  };

  SideviewEngine.prototype.rowFilters = ROW_FILTERS;

  /** One of the row-filter actions, from the card's menu or the list view: a preset, or 'clear'. */
  SideviewEngine.prototype.pickRowFilter = function (cardName, what) {
    if (what !== 'clear') return this.applyHeaderFilter(cardName, { op: what });
    var cardEl = this.cardElByName(cardName);
    var table = cardEl && cardEl.querySelector('.sideview-table');
    var vt = table && table._virtualTable;
    if (!vt || !vt.currentFilter) return false;
    this.clearHeaderFilter(cardName, cardEl);
    this.showToast('Cleared the row filter on ' + cardName, 'info');
    return true;
  };

  /** Close the open menu when `btn` opened it (a second press), and any other popover. */
  SideviewEngine.prototype.toggledOff = function (btn) {
    var existing = this._activePopover;
    if (!existing) return false;
    var same = existing._sourceBtn === btn;
    if (existing._closePopover) existing._closePopover();
    return same;
  };

  /** The card header's row-filter menu: the two presets and Clear. */
  SideviewEngine.prototype.openRowFilterMenu = function (cardEl, btn) {
    var self = this;
    if (this.toggledOff(btn)) return;
    var cardName = cardEl.dataset.cardName;
    var table = cardEl.querySelector('.sideview-table');
    var vt = table && table._virtualTable;
    if (!vt) return;
    var current = vt.currentFilter;
    this.openCardMenu(cardName, btn, 'Row filters for ' + cardName,
      ROW_FILTERS.concat([['clear', 'Clear row filter']]).map(function (entry) {
        var clear = entry[0] === 'clear';
        return {
          text: entry[1],
          attrs: clear
            ? { 'data-row-filter': entry[0], role: 'menuitem', 'aria-disabled': current ? null : 'true' }
            : { 'data-row-filter': entry[0], role: 'menuitemradio',
              'aria-checked': String(!!current && current.operator === entry[0]) },
          run: function () { self.pickRowFilter(cardName, entry[0]); }
        };
      }));
  };

  /** A column's missing-value badge (or its list-view button): show those rows, and offer to undo. */
  SideviewEngine.prototype.openNaMenu = function (cardName, colName, btn) {
    var self = this;
    if (this.toggledOff(btn)) return;
    if (!this.applyHeaderFilter(cardName, { col: colName, op: 'is_na' })) return;
    var items = [{
      text: 'Clear this filter',
      attrs: { 'data-na-action': 'clear', role: 'menuitem' },
      run: function () { self.pickRowFilter(cardName, 'clear'); }
    }];
    // a card of its own needs R to build it: the widget has none
    if (this.hasR()) {
      items.push({
        text: 'Open missing rows as a card',
        attrs: { 'data-na-action': 'open', role: 'menuitem' },
        run: function () {
          var meta = self.cardMetaByName(cardName);
          var el = meta && meta.element.querySelector('.sideview-table');
          var vt = el && el._virtualTable;
          if (vt) self.requestDerive({ op: 'missing', inputs: [cardName], args: { col: vt.sourceColName(colName) } });
        }
      });
    }
    this.openCardMenu(cardName, btn, 'Missing values in ' + colName, items);
  };

  /** A menu of one card under `btn`; an entry is {text, attrs, run}. */
  SideviewEngine.prototype.openCardMenu = function (cardName, btn, label, entries) {
    var self = this;
    var menu = document.createElement('div');
    menu.className = 'sideview-row-filter-menu';
    menu.setAttribute('role', 'menu');
    menu.setAttribute('aria-label', label);
    menu._sourceBtn = btn;
    menu._sideviewOwner = this;
    menu._cardName = cardName;
    var items = entries.map(function (entry) {
      var item = document.createElement('button');
      item.setAttribute('type', 'button');
      item.className = 'sideview-row-filter-item';
      item.setAttribute('tabindex', '-1');
      Object.keys(entry.attrs).forEach(function (k) {
        if (entry.attrs[k] !== null) item.setAttribute(k, entry.attrs[k]);
      });
      item.textContent = entry.text;
      item.addEventListener('click', function () {
        if (item.getAttribute('aria-disabled') === 'true') return;
        close(true);
        entry.run();
      });
      menu.appendChild(item);
      return item;
    });
    menu.addEventListener('keydown', function (e) {
      var at = items.indexOf(document.activeElement);
      var to = { ArrowDown: (at + 1) % items.length, ArrowUp: (at + items.length - 1) % items.length,
        Home: 0, End: items.length - 1 }[e.key];
      if (to !== undefined) {
        e.preventDefault();
        e.stopPropagation();
        items[to].focus();
      } else if (e.key === 'Escape') {
        e.preventDefault();
        e.stopPropagation();
        close(true);
      } else if (e.key === 'Tab') {
        close(true);
      } else {
        // Enter and Space press the focused item; no key reaches the canvas shortcuts
        e.stopPropagation();
      }
    });
    var onDoc = function (evt) {
      var t = evt.target;
      if (!(menu.contains && menu.contains(t)) && t !== btn && !(btn.contains && btn.contains(t))) close();
    };
    var timer = setTimeout(function () { document.addEventListener('mousedown', onDoc, true); }, 10);
    function close(refocus) {
      clearTimeout(timer);
      document.removeEventListener('mousedown', onDoc, true);
      if (menu.parentNode) menu.remove();
      if (self._activePopover === menu) self._activePopover = null;
      btn.setAttribute('aria-expanded', 'false');
      if (refocus) btn.focus();
    }
    menu._closePopover = close;
    var host = this.overlay || this.container;
    host.appendChild(menu);
    this._activePopover = menu;
    btn.setAttribute('aria-expanded', 'true');
    function reposition() {
      if (!menu.parentNode) return;
      var b = btn.getBoundingClientRect(), h = host.getBoundingClientRect();
      // a button scrolled or minimized out of view closes the menu
      if (b.width === 0 && b.height === 0) { close(); return; }
      var hostW = host.clientWidth || h.width || 800;
      var hostH = host.clientHeight || h.height || 600;
      // the toolbar and the AI bar lie over the overlay: stay between them
      var ceil = 8, floor = hostH - 8;
      var tools = self.container.querySelector('.sideview-toolbar');
      var toolsRect = tools && tools.getBoundingClientRect();
      if (toolsRect && toolsRect.height) ceil = Math.max(ceil, toolsRect.bottom - h.top + 8);
      var bar = self.container.querySelector('.sideview-ai-bar');
      var barRect = bar && bar.getBoundingClientRect();
      if (barRect && barRect.height) floor = Math.min(floor, barRect.top - h.top - 8);
      menu.style.maxHeight = (floor - ceil) + 'px';
      var w = menu.offsetWidth || 220, mh = menu.offsetHeight || 100;
      var top = b.bottom - h.top + 4;
      if (top + mh > floor) top = b.top - h.top - mh - 4;
      menu.style.left = Math.max(8, Math.min(hostW - w - 8, b.right - h.left - w)) + 'px';
      menu.style.top = Math.max(ceil, Math.min(floor - mh, top)) + 'px';
    }
    menu._reposition = reposition;
    reposition();
    items[0].focus();
  };

  // Busy state for the AI bar and Copilot while R waits on the model.
  SideviewEngine.prototype.setAiBusy = function (busy) {
    var self = this;
    this.aiBusy = !!busy;
    if (this._aiBusyTimer) { clearTimeout(this._aiBusyTimer); this._aiBusyTimer = null; }
    var bar = this.container.querySelector('.sideview-ai-bar');
    if (bar) {
      bar.classList.toggle('is-busy', this.aiBusy);
      bar.setAttribute('aria-busy', this.aiBusy ? 'true' : 'false');
    }
    var buttons = this.container.querySelectorAll('[data-action="send-ai"], .sideview-chat-send');
    for (var i = 0; i < buttons.length; i++) {
      var b = buttons[i];
      if (this.aiBusy) {
        if (!b.dataset.idleLabel) b.dataset.idleLabel = b.textContent;
        b.textContent = 'Thinking...';
        b.disabled = true;
      } else {
        if (b.dataset.idleLabel) b.textContent = b.dataset.idleLabel;
        b.disabled = false;
      }
    }
    // Never leave the bar stuck if a reply is lost.
    if (this.aiBusy) {
      this._aiBusyTimer = setTimeout(function () { self.setAiBusy(false); }, 180000);
    }
  };

  // ---- list view (text-first alternative to the canvas) ---------------------------------

  SideviewEngine.prototype.noCode = function () { return isNoCode(this.generatedCode); };

  SideviewEngine.prototype.iconHtml = function (name) { return icon(name); };

  // Is there an LLM behind the Copilot? A module without llm_fn hides it (sv-no-llm); a module
  // with one shows it; otherwise R must say so with data-sv-llm="true".
  SideviewEngine.prototype.llmAvailable = function () {
    var c = this.container;
    if (c.classList.contains('sv-no-llm')) return false;
    if (c.getAttribute && c.getAttribute('data-sv-llm') === 'true') return true;
    return typeof this.options.ns === 'string';
  };

  // A reply hook for the list view; a failing hook never breaks the reply handler.
  SideviewEngine.prototype.listHook = function (name) {
    var lv = this.listView;
    if (!lv || typeof lv[name] !== 'function') return;
    try { lv[name].apply(lv, Array.prototype.slice.call(arguments, 1)); } catch (e) {
      if (typeof console !== 'undefined' && console.warn) console.warn('[Sideview] list view ' + name + ':', e);
    }
  };

  /**
   * Switch between the canvas and the list view. The hidden side leaves the accessibility tree
   * (hidden + aria-hidden), the toggles follow, the switch is announced and focus moves to the list's
   * first heading (or back to the container). opts.silent (the starting view): none of the last two.
   */
  SideviewEngine.prototype.setView = function (mode, opts) {
    if (mode !== 'canvas' && mode !== 'list') return this.view;
    if (mode === this.view || this._destroyed) return this.view;
    if (this.access) this.access.cancelConnect();
    var self = this;
    var silent = !!(opts && opts.silent);
    var list = mode === 'list';
    if (list) {
      if (!this.listView) {
        if (typeof global.SideviewListView !== 'function') {
          if (typeof console !== 'undefined' && console.warn) console.warn('[Sideview] sv-listview.js is not loaded');
          return this.view;
        }
        this.listView = new global.SideviewListView(this);
        if (this.dmRows.length) this.listView.onSuggested({ candidates: this.dmRows });
      }
      // a maximized card and an open popover belong to the canvas
      this.closeActivePopover();
      this.cards.forEach(function (card) {
        var el = card.element;
        if (el && el.classList.contains('is-maximized')) {
          self.toggleMaximizeCard(el, el.querySelector('[data-action="maximize-card"]'));
        }
      });
      // a hidden card measures 0: remember the sizes so a saved state keeps them
      var geom = {};
      this.cards.forEach(function (card) {
        var el = card.element;
        if (el && el.offsetWidth) geom[card.id] = { w: el.offsetWidth, h: el.offsetHeight };
      });
      this._hiddenGeom = geom;
    }
    this.view = mode;
    [this.viewport, this.minimap, this.svg, this.hitSvg].forEach(function (el) {
      if (!el) return;
      el.hidden = list;
      if (list) el.setAttribute('aria-hidden', 'true'); else el.removeAttribute('aria-hidden');
    });
    if (this.listView) {
      this.listView.el.hidden = !list;
      if (list) { this.listView.refresh(); this.movePanes('list'); } else this.movePanes('drawer');
    }
    var toggles = this.container.querySelectorAll('[data-sv-view-toggle]');
    for (var i = 0; i < toggles.length; i++) toggles[i].setAttribute('aria-pressed', list ? 'true' : 'false');
    if (!list) {
      this._hiddenGeom = null;
      // the first layout was deferred because the list view was showing: do it now the canvas is visible
      if (this._needsInitialLayout && this.container.clientWidth > 0) {
        this._needsInitialLayout = false;
        if (this.arrangeCards(true) && !this._restoredView) this.fitAll({ maxScale: 1, minScale: Math.max(READABLE_SCALE, this.minScaleNow()) });
        this.scheduleSnapshot();
      }
      // the tables were hidden while their rows may have changed: measure and draw them again
      this.cards.forEach(function (card) {
        var vt = card.element && card.element._virtualTable;
        if (vt && vt.render) vt.render();
      });
      this.drawPendingDm();
      this.scheduleConnectorUpdate();
    }
    this.container.classList.toggle('sv-view-list', list);
    if (!silent) {
      this.announce(list ? 'List view' : 'Canvas view');
      if (list) {
        var h = this.listView && this.listView.el.querySelector('h2');
        if (h) { try { h.focus({ preventScroll: false }); } catch (e) { h.focus(); } }
      } else {
        try { this.container.focus({ preventScroll: true }); } catch (e) { this.container.focus(); }
      }
      this.scheduleSnapshot();
    }
    return this.view;
  };

  // ---- live-region announcements ----------------------------------------------------

  SideviewEngine.prototype.ensureAnnouncer = function () {
    var el = this.container.querySelector('.sideview-announcer');
    if (!el) {
      el = document.createElement('div');
      el.className = 'sideview-announcer sv-sr-only';
      el.setAttribute('aria-live', 'polite');
      el.setAttribute('role', 'status');
      el.setAttribute('aria-atomic', 'true');
      this.container.appendChild(el);
    }
    return el;
  };

  // Queue text for the polite live region. Messages are at least 500 ms apart; text equal to the
  // previous message is cleared and set again 50 ms later so a screen reader speaks it again.
  // The queue keeps the latest 3 messages, and a message with opts.coalesce replaces a queued one with
  // the same tag, so a burst never reads stale text. opts.assertive speaks at once through a
  // role="alert" region (used for errors). Every call is logged (announceLog, the last 50).
  SideviewEngine.prototype.announce = function (text, opts) {
    if (this._annDestroyed) return;
    if (text === undefined || text === null || text === '') return;
    text = String(text);
    this.announceLog.push(text);
    if (this.announceLog.length > 50) this.announceLog.shift();
    if (opts && opts.assertive) { this.speakAlert(text); return; }
    var tag = opts && opts.coalesce ? opts.coalesce : null;
    if (tag) this._annQueue = this._annQueue.filter(function (m) { return m.tag !== tag; });
    this._annQueue.push({ text: text, tag: tag });
    while (this._annQueue.length > 3) this._annQueue.shift();
    this.pumpAnnouncements();
  };

  SideviewEngine.prototype.speakAlert = function (text) {
    var el = this.container.querySelector('.sideview-announcer-alert');
    if (!el) {
      el = document.createElement('div');
      el.className = 'sideview-announcer-alert sv-sr-only';
      el.setAttribute('role', 'alert');
      this.container.appendChild(el);
    }
    el.textContent = '';
    setTimeout(function () { el.textContent = text; }, 50);
  };

  SideviewEngine.prototype.pumpAnnouncements = function () {
    var self = this;
    if (this._annTimer || !this._annQueue.length || this._annDestroyed) return;
    var wait = Math.max(0, this._annNextAt - Date.now());
    this._annTimer = setTimeout(function () {
      self._annTimer = null;
      if (self._annDestroyed) return;
      var item = self._annQueue.shift();
      if (item === undefined) return;
      var msg = item.text;
      var el = self.ensureAnnouncer();
      var repeat = msg === self._annPrev;
      self._annPrev = msg;
      self._annNextAt = Date.now() + 500 + (repeat ? 50 : 0);
      if (repeat) {
        el.textContent = '';
        if (self._annRepTimer) clearTimeout(self._annRepTimer);
        self._annRepTimer = setTimeout(function () {
          self._annRepTimer = null;
          if (!self._annDestroyed) el.textContent = msg;
        }, 50);
      } else {
        el.textContent = msg;
      }
      self.pumpAnnouncements();
    }, wait);
  };

  var STEP_KIND_WORDS = {
    join: 'Join', filter: 'Filter', arrange: 'Sort', mutate: 'Mutate', recode: 'Recode',
    summarise: 'Summarise', pivot: 'Reshape', supp: 'SUPP merge', derive: 'Derived table', stack: 'Stack',
    compare: 'Compare', custom: 'Custom'
  };

  // The announced kind of a step: a stack or compare derive step has its own word
  function stepKindWord(s) {
    if (s.kind !== 'derive') return s.kind;
    if (s.op === 'stack') return 'stack';
    if (/^compare_/.test(String(s.op))) return 'compare';
    return s.kind;
  }

  // "Join step added. 3 steps." / "Undone. 2 steps." / "Redone. 3 steps."
  SideviewEngine.prototype.stepAnnouncement = function (kind, verb, count) {
    var n = count + (count === 1 ? ' step.' : ' steps.');
    if (verb === 'undone') return 'Undone. ' + n;
    if (verb === 'redone') return 'Redone. ' + n;
    var word = Object.prototype.hasOwnProperty.call(STEP_KIND_WORDS, kind) ? STEP_KIND_WORDS[kind] : 'Pipeline';
    return word + ' step ' + verb + '. ' + n;
  };

  // Called from the pipeline's change emit: say what changed, by diffing the step list.
  SideviewEngine.prototype.announceStepChange = function (label) {
    var steps = (this.pipeline && this.pipeline.steps) || [];
    var now = steps.map(function (s) { return { id: s.id, kind: stepKindWord(s) }; });
    var prev = this._annSteps;
    this._annSteps = now;
    if (label === 'checks' || label === 'pipe' || label === 'tables' || label === 'load' || label === 'refresh') return;
    var n = now.length;
    var co = { coalesce: 'step' };
    if (label === 'undo') { this.announce(this.stepAnnouncement(null, 'undone', n), co); return; }
    if (label === 'redo') { this.announce(this.stepAnnouncement(null, 'redone', n), co); return; }
    var ids = function (a) { return a.map(function (x) { return x.id; }); };
    var added = now.filter(function (x) { return ids(prev).indexOf(x.id) < 0; });
    var removed = prev.filter(function (x) { return ids(now).indexOf(x.id) < 0; });
    if (added.length && !removed.length) {
      var self = this;
      added.forEach(function (x) { if (x.kind === 'join') self._annWatch[x.id] = true; });
      this.announce(this.stepAnnouncement(added.length === 1 ? added[0].kind : null, 'added', n), co);
    } else if (removed.length && !added.length) {
      if (removed.length > 1 || label === 'clear') this.announce('Steps cleared.', co);
      else this.announce(this.stepAnnouncement(removed[0].kind, 'removed', n), co);
    }
  };

  // `key` (optional) names a toast that is updated in place instead of stacked, e.g. progress.
  SideviewEngine.prototype.showToast = function (message, type, key, opts) {
    var stack = this.container.querySelector('.sideview-toast-stack');
    if (!stack) {
      stack = document.createElement('div');
      stack.className = 'sideview-toast-stack';
      this.container.appendChild(stack);
    }
    // Errors are alerts (spoken at once); every other toast is spoken through the polite announcer.
    var isError = type === 'danger' || type === 'error';
    var silent = opts && opts.silent;
    var toast = null;
    if (key) {
      var live = stack.querySelectorAll('.sideview-toast');
      for (var i = 0; i < live.length; i++) {
        if (live[i].getAttribute('data-toast-key') === String(key)) toast = live[i];
      }
    }
    if (toast && isError && toast.getAttribute('data-toast-type') !== String(type || '')) {
      // a new alert element, so role="alert" is announced
      clearTimeout(toast._hideTimer);
      clearTimeout(toast._removeTimer);
      toast.remove();
      toast = null;
    }
    if (toast) {
      clearTimeout(toast._hideTimer);
      clearTimeout(toast._removeTimer);
      var typeChanged = toast.getAttribute('data-toast-type') !== String(type || '');
      toast.className = 'sideview-toast visible ' + (type ? 'sideview-toast-' + type : '');
      toast.textContent = message;
      toast.setAttribute('data-toast-type', type || '');
      if (isError) toast.setAttribute('role', 'alert'); else toast.removeAttribute('role');
      if (!isError && !silent && typeChanged) this.announce(message);
    } else {
      toast = document.createElement('div');
      toast.className = 'sideview-toast ' + (type ? 'sideview-toast-' + type : '');
      toast.textContent = message;
      toast.setAttribute('data-toast-type', type || '');
      if (isError) toast.setAttribute('role', 'alert');
      if (key) toast.setAttribute('data-toast-key', String(key));
      stack.appendChild(toast);
      setTimeout(function () {
        toast.classList.add('visible');
      }, 10);
      if (!isError && !silent) this.announce(message);
    }
    var action = opts && opts.action;
    if (action) {
      // a real button after the text (writing the text again above removed any earlier one)
      var shown = toast;
      var btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'sideview-btn sideview-toast-action';
      btn.textContent = action.label;
      btn.addEventListener('click', function () {
        clearTimeout(shown._hideTimer);
        action.run();
        shown.remove();
      });
      toast.appendChild(btn);
    }
    // Errors carry a fix hint, and a button needs time to be reached: both stay up longer.
    var ttl = (isError || type === 'warning' || action) ? 9000 : 4500;
    // a sticky toast describes a mode: it stays until dismissToast()
    if (opts && opts.sticky) return;
    toast._hideTimer = setTimeout(function () {
      toast.classList.remove('visible');
      toast._removeTimer = setTimeout(function () { toast.remove(); }, 300);
    }, ttl);
  };

  /** Remove a keyed toast now: its button has nothing left to do. */
  SideviewEngine.prototype.dismissToast = function (key) {
    var live = this.container.querySelectorAll('.sideview-toast');
    for (var i = 0; i < live.length; i++) {
      if (live[i].getAttribute('data-toast-key') !== String(key)) continue;
      clearTimeout(live[i]._hideTimer);
      clearTimeout(live[i]._removeTimer);
      var held = live[i].contains(document.activeElement);
      live[i].remove();
      // focus stays on the canvas, so its keys keep working
      if (held) this.container.focus({ preventScroll: true });
    }
  };

  var LAZY_ERROR_HINT = 'This step may need data in R: move collect() above it.';

  SideviewEngine.prototype.registerShinyHandlers = function () {
    var self = this;
    if (typeof global.Shiny === 'undefined' || typeof global.Shiny.addCustomMessageHandler !== 'function') {
      return;
    }

    // Code update from R server
    self.onMessage('sideview_console_result', function (data) {
      if (data && data.message) {
        self.showToast(data.message, data.success ? 'success' : 'warning');
      }
    });

    self.onMessage('sideview_inject_result', function (data) {
      if (data && data.message) {
        self.showToast(data.message, data.success ? 'success' : 'warning');
      }
    });

    self.onMessage('sideview_eval_result', function (data) {
      if (data && data.message) {
        var text = data.message;
        // A step that works on a data frame may have no arrow / duckdb translation.
        if (!data.success && self.pipeline.hasLazy()) text += ' ' + LAZY_ERROR_HINT;
        self.showToast(text, data.success ? 'success' : 'danger');
      }
    });

    // The browser-side pipeline composes the code. Per-event echoes from R
    // (source "event") are ignored, Copilot replies wait for the user to press
    // "Replace pipeline", auto-clean code is appended as a step, and anything
    // else (AI bar, older servers) replaces the pipeline, undoably.
    self.onMessage('sideview_code_update', function (data) {
      if (!data) return;
      var src = data.source || '';
      if (src === 'event' || src === 'copilot') return;
      if (src === 'auto_clean') {
        if (!isNoCode(data.code)) {
          self.pipeline.add({ kind: 'custom', code: String(data.code).trim(), label: 'auto-clean' }, 'auto_clean');
          self.showToast('Added the auto-clean step to the pipeline', 'success');
        }
        return;
      }
      self.updateDrawerCode(data.code, src === 'ai' ? 'AI code' : 'code from R');
    });

    self.onMessage('sideview_ai_status', function (data) {
      self.setAiBusy(false);
      if (data && data.message) {
        self.showToast(data.message, data.success ? 'success' : 'danger');
      }
    });

    self.onMessage('sideview_copilot_reply', function (data) {
      self.setAiBusy(false);
      if (!data) return;
      var chatMessages = self.container.querySelector('.sideview-chat-messages');
      if (!chatMessages) return;

      var assistantBubble = document.createElement('div');
      assistantBubble.className = 'sideview-chat-bubble sideview-chat-assistant';

      // Keep the reply's order: prose before the code, the code, then prose after it.
      var parts = global.SideviewPipeline.splitReply(data.text);
      var hasCode = !!(data.code && data.code.trim());
      var addText = function (txt) {
        var textEl = document.createElement('div');
        textEl.className = 'sideview-chat-bubble-text';
        textEl.textContent = txt;
        assistantBubble.appendChild(textEl);
      };
      if (parts.before) {
        addText(parts.before);
      } else if (hasCode && !parts.after) {
        addText('Here is the requested tidyverse transformation:');
      } else if (!hasCode && data.text) {
        addText(data.text);
      }

      if (hasCode) {
        var codeEl = document.createElement('pre');
        codeEl.className = 'sideview-chat-code';
        codeEl.textContent = data.code.trim();
        assistantBubble.appendChild(codeEl);

        var actionsEl = document.createElement('div');
        actionsEl.className = 'sideview-chat-code-actions';

        var replaceBtn = document.createElement('button');
        replaceBtn.className = 'sideview-btn sideview-btn-sm sideview-chat-replace-btn';
        replaceBtn.dataset.action = 'chat-replace-pipeline';
        replaceBtn.textContent = 'Replace Pipeline';

        var insertBtn = document.createElement('button');
        insertBtn.className = 'sideview-btn sideview-btn-sm sideview-btn-primary sideview-chat-insert-btn';
        insertBtn.dataset.action = 'chat-insert-editor';
        insertBtn.textContent = 'Insert into Editor';

        actionsEl.appendChild(replaceBtn);
        actionsEl.appendChild(insertBtn);
        assistantBubble.appendChild(actionsEl);
      }
      if (parts.after) addText(parts.after);

      chatMessages.appendChild(assistantBubble);
      chatMessages.scrollTop = chatMessages.scrollHeight;
      if (hasCode) {
        var nLines = data.code.trim().split(/\r?\n/).length;
        self.announce('Copilot replied, ' + nLines + (nLines === 1 ? ' line' : ' lines') + ' of code.');
      } else {
        self.announce('Copilot replied.');
      }
    });

    // Row window for a large card (reply to sideview_rows_request)
    self.onMessage('sideview_rows', function (data) {
      if (!data || data.card_id === undefined) return;
      var meta = self.cards.get(data.card_id);
      if (!meta) {
        self.cards.forEach(function (m) { if (m.name === data.card_id) meta = m; });
      }
      var vt = meta ? (meta.virtualTable || (meta.element ? meta.element._virtualTable : null)) : null;
      if (data.error) {
        self.showToast('Could not load rows: ' + data.error, 'warning');
        return;
      }
      if (vt && typeof vt.receiveRows === 'function') {
        vt.receiveRows(data);
        self.scheduleConnectorUpdate();
      }
    });

    // Suggested mappings from server
    self.onMessage('sideview_suggested_mappings', function (data) {
      if (!data) return;
      // open: true draws a dm's keys and says so; false only brings drawn ones up to date;
      // no open field is an Auto Map reply
      if (data.open === true) self.showDmSuggestions(data.candidates, true);
      else if (data.open === false) self.updateDmSuggestions(data.candidates);
      else { self.renderSuggestedSplines(data); self.listHook('onSuggested', data); }
    });

    // Column profile computed in R on the full data (reply to column_profile_request)
    self.onMessage('sideview_column_profile', function (data) {
      self.onColumnProfile(data);
    });

    // Rule row count from R (reply to rule_check_request)
    self.onMessage('sideview_rule_check', function (data) {
      self.onRuleCheck(data);
    });

    // Workspace written by R (reply to state_save)
    self.onMessage('sideview_state_saved', function (data) {
      if (!data || data.cancelled) return;
      if (data.error) self.showToast('Workspace not saved: ' + data.error, 'danger');
      else self.showToast('Workspace saved to ' + data.path, 'success');
    });

    // Workspace chosen in RStudio's dialog (reply to state_open_request)
    self.onMessage('sideview_state_loaded', function (data) {
      if (!data || data.cancelled) return;
      if (data.error) { self.showToast('Workspace not opened: ' + data.error, 'danger'); return; }
      try { self.openState(JSON.parse(data.json)); } catch (err) {
        self.showToast('Workspace not opened: ' + err.message, 'danger');
      }
    });

    // Cards, state and highlights driven from R (a module's sideview_proxy)
    self.onMessage('sideview_card_add', function (data) {
      if (!data || !data.card) return;
      var known = !!(data.card.name && self.cardMetaByName(data.card.name));
      var pend = data.card.derived && data.request_id !== undefined && data.request_id !== null
        ? self.derivePending[String(data.request_id)] : null;
      self.addCardFromR(data.card);
      if (data.card.derived && data.card.name && self.cardMetaByName(data.card.name)) {
        self.derivedArrived(data, pend, known);
        return;
      }
      // the first population (initial) and a name already on the canvas are not announced
      if (!data.initial && !known && data.card.name && self.cardMetaByName(data.card.name)) {
        self.announce('Table ' + data.card.name + ' added.');
      }
    });
    self.onMessage('sideview_derive_result', function (data) { self.derivedFailed(data); });
    self.onMessage('sideview_card_replace', function (data) {
      if (data && data.card) {
        if (self.replaceCard(data.card)) self.announce('Table ' + data.card.name + ' replaced.');
      }
    });
    self.onMessage('sideview_card_remove', function (data) {
      // R removed it: a derived table R no longer holds is not asked of R again before an input comes back
      if (data && data.name && self.pipeline.steps.some(function (st) { return st.kind === 'derive' && st.table === data.name; })) {
        self._rRemoved[String(data.name)] = true;
      }
      if (data && self.removeCard(data.name)) self.announce('Table ' + data.name + ' removed.');
    });
    // display and codegen only: the browser composes the code, R evaluates nothing
    self.onMessage('sideview_code_style', function (data) {
      if (data) self.pipeline.setStyle(data.style);
    });
    self.onMessage('sideview_state_set', function (data) {
      if (!data || data.state === undefined || data.state === null) return;
      var state;
      try { state = typeof data.state === 'string' ? JSON.parse(data.state) : data.state; } catch (err) {
        self.showToast('State not applied: ' + err.message, 'danger');
        return;
      }
      self.clearOperations(true);
      var out = self.applyState(state, { silent: true });
      self.pipeline.undoStack = [];
      self.pipeline.redoStack = [];
      if (out.missing.length) self.showToast(stateSummary(out), 'warning');
    });
    // A module started without llm_fn: hide the AI bar and the Copilot tab.
    self.onMessage('sideview_llm', function (data) {
      self.container.classList.toggle('sv-no-llm', !!data && data.enabled === false);
      if (self.listView) self.listView.updateSections();
    });
    self.onMessage('sideview_highlight', function (data) {
      if (data) self.highlightColumns(data.name, data.cols);
    });

    // A short notice from R (the preview fallback, codebook progress). showToast uses textContent.
    self.onMessage('sideview_toast', function (data) {
      if (!data || !data.text) return;
      self.showToast(String(data.text), data.type || 'info', data.id);
      // The notice is about a card whose link was lost: it answers from its preview from now on.
      if (data.card) self.markCardPreview(String(data.card));
    });

    // Tag changes on other cards after R re-resolved the CDISC tags: {tags: {card_id: tag | null}}.
    // An id this canvas does not hold (a card since removed) is ignored without a word.
    self.onMessage('sideview_cdisc_update', function (data) {
      if (data && data.tags) self.setCdiscTags(data.tags);
    });

    // Spec check results from R (Load spec..., a module's card change): {spec, cards, code?, notice?}.
    self.onMessage('sideview_spec_update', function (data) {
      if (data) self.setSpec(data);
    });

    // Codebook written by R (reply to codebook_export)
    self.onMessage('sideview_codebook_saved', function (data) {
      if (!data || data.cancelled) return;
      if (data.error) { self.showToast('Codebook not saved: ' + data.error, 'danger'); return; }
      if (typeof data.csv === 'string') {
        // a module: R sends the text, the browser saves it
        self.lastCodebookCsv = data.csv;
        try {
          downloadText(data.csv, String(data.filename || 'codebook.csv'), 'text/csv');
          self.showToast('Codebook downloaded.', 'success');
        } catch (err) {
          self.showToast('Download blocked: ' + err.message, 'danger');
        }
        return;
      }
      self.showToast('Codebook saved to ' + data.path, 'success');
    });

    // Report written by R (reply to report_export)
    self.onMessage('sideview_report_saved', function (data) {
      if (!data || data.cancelled) return;
      if (data.error) { self.showToast('Report not saved: ' + data.error, 'danger'); return; }
      if (typeof data.qmd === 'string') {
        // a module: R sends the text, the browser saves it
        self.lastReportQmd = data.qmd;
        try {
          downloadText(data.qmd, String(data.filename || 'report.qmd'), 'text/markdown');
          self.showToast('Report downloaded.', 'success');
        } catch (err) {
          self.showToast('Download blocked: ' + err.message, 'danger');
        }
        return;
      }
      var msg = 'Report saved to ' + data.path + (data.html ? ' and rendered to ' + data.html : '');
      self.showToast(msg + (data.note ? '. ' + data.note : '.'), data.html || !data.note ? 'success' : 'info', 'report-render');
    });

    // Join diagnostics computed in R on the full data (reply to join_diagnostics_request)
    self.onMessage('sideview_supp_check', function (data) {
      self.onSuppCheck(data);
    });

    self.onMessage('sideview_stack_check', function (data) {
      self.onStackCheck(data);
    });

    self.onMessage('sideview_compare', function (data) {
      self.onCompare(data);
    });

    self.onMessage('sideview_join_diagnostics', function (data) {
      self.onJoinDiagnostics(data);
    });

    // Discrepancy report update
    self.onMessage('sideview_discrepancies', function (data) {
      if (!data) return;
      // Shiny serialises data frames column-wise and length-1 vectors as scalars.
      data.fuzzy_matches = rowsFromColumns(data.fuzzy_matches);
      data.exact_matches = asArray(data.exact_matches);
      data.only_in_x = asArray(data.only_in_x);
      data.only_in_y = asArray(data.only_in_y);
      self.lastDiscrepancy = data;

      var discPane = self.container.querySelector('.sideview-discrepancy-pane') ||
                     self.container.querySelector('#sideview-discrepancy-content');
      var discContent = discPane ? (discPane.querySelector('.sideview-discrepancy-content') || discPane) : null;
      if (!discContent) {
        var drawerContent = self.container.querySelector('.sideview-drawer-content');
        if (drawerContent) {
          discPane = document.createElement('div');
          discPane.className = 'sideview-tab-pane sideview-discrepancy-pane';
          discPane.dataset.pane = 'discrepancy';
          discPane.style.display = 'none';
          drawerContent.appendChild(discPane);
          discContent = discPane;
        }
      }

      if (discContent) {
        var exactCnt = (data.exact_matches || []).length;
        var fuzzyCnt = (data.fuzzy_matches || []).length;
        var diffCnt = (data.only_in_x || []).length + (data.only_in_y || []).length;
        var discHtml = [
          '<div class="sideview-discrepancy-card">',
          '  <div class="sideview-discrepancy-summary">',
          '    <span>' + escapeHtml(data.from_table || 'Table 1') + ' ↔ ' + escapeHtml(data.to_table || 'Table 2') + '</span>',
          '    <span>' + exactCnt + ' matched · ' + fuzzyCnt + ' fuzzy · ' + diffCnt + ' diff</span>',
          '  </div>'
        ];
        // R compares the rows it holds: for a lazy card, its preview only (labelled, not rerun)
        var discParts = previewParts(self, [data.from_table, data.to_table]);
        var discNote = basisNoteText(discParts);
        if (discNote) discHtml.push('  ' + basisNoteHtml(discParts));
        if (fuzzyCnt > 0 || (data.only_in_x && data.only_in_x.length > 0)) {
          var cleanTitle = discNote ? ' title="' + escapeHtml('Cleanups suggested from the first ' +
            discNote.replace(/^Based on the first /, '')) + '"' : '';
          discHtml.push('  <button class="sideview-btn sideview-btn-auto-clean" data-action="apply-auto-clean"' +
            cleanTitle + '>Apply Suggested Cleanups</button>');
        }
        discHtml.push('</div>');
        discHtml.push('<pre class="sideview-code-block"><code class="sideview-code-text">' + escapeHtml(self.generatedCode || '# Discrepancy checked') + '</code></pre>');
        discContent.innerHTML = discHtml.join('');
      }

      var targetCards = [];
      if (data.from_table) {
        var c1 = self.container.querySelector('[data-card-name="' + cssEscape(data.from_table) + '"]');
        if (c1) targetCards.push(c1);
      }
      if (data.to_table) {
        var c2 = self.container.querySelector('[data-card-name="' + cssEscape(data.to_table) + '"]');
        if (c2) targetCards.push(c2);
      }
      var scope = targetCards.length > 0 ? targetCards : [self.container];

      var searchCells = [];
      scope.forEach(function (el) {
        var found = el.querySelectorAll('td');
        for (var i = 0; i < found.length; i++) {
          searchCells.push(found[i]);
        }
      });

      // Highlight discrepancy cells in connected tables
      if (data.fuzzy_matches.length) {
        var fuzzyValues = {};
        data.fuzzy_matches.forEach(function (pair) {
          if (pair.x !== null && pair.x !== undefined) fuzzyValues[String(pair.x)] = true;
          if (pair.y !== null && pair.y !== undefined) fuzzyValues[String(pair.y)] = true;
        });
        searchCells.forEach(function (c) {
          if (fuzzyValues[c.textContent.trim()]) c.classList.add('sideview-discrepancy-fuzzy');
        });
      }

      if (data.only_in_x.length || data.only_in_y.length) {
        var diffValues = data.only_in_x.concat(data.only_in_y).map(String);
        searchCells.forEach(function (c) {
          if (diffValues.indexOf(c.textContent.trim()) !== -1) {
            c.classList.add('sideview-discrepancy-diff');
          }
        });
      }
    });
  };

  // Factory entry point for Sideview
  function initSideview(container, options) {
    var target = container;
    if (!target) {
      target = document.querySelector('.sideview-container') || document.body;
    }
    var instance = new SideviewEngine(target, options);
    instance.container._sideviewInstance = instance;
    global.sideviewInitialized = true;
    global._sideviewInstance = instance;
    if (typeof window !== 'undefined') {
      window.sideviewInitialized = true;
      window._sideviewInstance = instance;
    }
    return instance;
  }

  // Export globally
  global.initSideview = initSideview;
  global.VirtualTable = VirtualTable;
  global.SideviewVirtualTable = VirtualTable;
  global.Sideview = {
    init: initSideview,
    Engine: SideviewEngine,
    VirtualTable: VirtualTable
  };

})(typeof window !== 'undefined' ? window : (typeof global !== 'undefined' ? global : this));
