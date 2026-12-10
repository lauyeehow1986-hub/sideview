# Source R files if running standalone without package installed
if (!"package:sideview" %in% search()) {
  r_files <- list.files(c("R", "../R", "../../R"), pattern = "\\.[Rr]$", full.names = TRUE)
  for (f in r_files) source(f)
}

`%||%` <- function(x, y) if (is.null(x)) y else x

test_that("sv_build_schema_context summarizes single tabular card safely", {
  card <- sv_normalize(mtcars, name = "CarsData")
  schema <- sv_build_schema_context(card, ai_values = TRUE)

  expect_type(schema, "character")
  expect_length(schema, 1L)
  expect_true(grepl("CarsData", schema))
  expect_true(grepl("32 rows", schema, ignore.case = TRUE))
  expect_true(grepl("11 col", schema, ignore.case = TRUE))
  expect_true(grepl("mpg", schema))
  expect_true(grepl("range", schema, ignore.case = TRUE))

  # Ensure raw full dump is not leaked (mtcars has 32 rows, should not dump all row values)
  # Check that it doesn't contain a raw dataframe printout like "Mazda RX4"
  expect_false(grepl("Mazda RX4", schema))
})

test_that("sv_build_schema_context summarizes factor, character, and date columns", {
  df <- data.frame(
    category = factor(rep(c("Alpha", "Beta", "Gamma"), length.out = 100)),
    city = rep(c("Tokyo", "London", "Paris", "Berlin"), length.out = 100),
    event_date = seq(as.Date("2024-01-01"), by = "day", length.out = 100),
    score = rnorm(100, mean = 50, sd = 5),
    stringsAsFactors = FALSE
  )
  card <- sv_normalize(df, name = "Metrics")
  schema <- sv_build_schema_context(card, ai_values = TRUE)

  expect_true(grepl("Metrics", schema))
  expect_true(grepl("category", schema))
  expect_true(grepl("Alpha", schema))
  expect_true(grepl("event_date", schema))
  expect_true(grepl("2024-01-01", schema))
})

test_that("sv_build_schema_context handles missing values and truncated categories", {
  df <- data.frame(
    id = 1:50,
    tags = paste0("tag_", 1:50), # 50 distinct categories
    val_na = c(10, 20, NA, 40, NA, rep(NA, 45)),
    all_na = as.numeric(rep(NA, 50)),
    stringsAsFactors = FALSE
  )
  card <- sv_normalize(df, name = "TagTable")
  schema <- sv_build_schema_context(card)

  expect_true(grepl("TagTable", schema))
  expect_true(grepl("tags", schema))
  # Should truncate categories rather than dump all 50
  expect_false(grepl("tag_49", schema))
  expect_true(grepl("val_na", schema))
  expect_true(grepl("all_na", schema))
})

test_that("sv_build_schema_context handles multiple cards, empty lists, and non-tabular cards", {
  # Empty input
  expect_equal(sv_build_schema_context(list()), "")

  # Multiple cards
  c1 <- sv_normalize(data.frame(a = 1:5), name = "T1")
  c2 <- sv_normalize(data.frame(b = c("x", "y")), name = "T2")
  schema <- sv_build_schema_context(list(c1, c2))
  expect_true(grepl("T1", schema))
  expect_true(grepl("T2", schema))

  # Card with NULL data or widget
  null_card <- structure(
    list(id = "card_widget", name = "MyWidget", type = "widget", data = NULL),
    class = c("sideview_card", "list")
  )
  schema_null <- sv_build_schema_context(null_card)
  expect_true(grepl("MyWidget", schema_null))
  expect_true(grepl("widget|no tabular data", schema_null, ignore.case = TRUE))
})

test_that("sv_build_prompt formats system instructions and combines schema context", {
  prompt_info <- sv_build_prompt(
    user_prompt = "Join sales and customers on customer_id and sum amount",
    schema_context = "Table: sales (customer_id, amount)\nTable: customers (customer_id, name)"
  )

  expect_type(prompt_info, "list")
  expect_true("system_message" %in% names(prompt_info) || "system" %in% names(prompt_info))
  expect_true("user_message" %in% names(prompt_info) || "user" %in% names(prompt_info))

  sys_msg <- prompt_info$system_message %||% prompt_info$system
  usr_msg <- prompt_info$user_message %||% prompt_info$user

  # System message should instruct clean tidyverse R code in ```r blocks
  expect_true(grepl("tidyverse|dplyr", sys_msg, ignore.case = TRUE))
  expect_true(grepl("```r", sys_msg))

  # User message contains the prompt and schema
  expect_true(grepl("Join sales and customers", usr_msg))
  expect_true(grepl("customer_id", usr_msg))
})

test_that("sv_extract_code extracts code from various markdown fences and raw text", {
  # Standard ```r ... ```
  res1 <- sv_extract_code("Here is your solution:\n```r\nmtcars |> filter(mpg > 20)\n```\nEnjoy!")
  expect_equal(res1, "mtcars |> filter(mpg > 20)")

  # Uppercase ```R ... ```
  res2 <- sv_extract_code("```R\nlibrary(dplyr)\niris |> count(Species)\n```")
  expect_equal(res2, "library(dplyr)\niris |> count(Species)")

  # Generic ``` ... ```
  res3 <- sv_extract_code("```\nx <- 1:10\nmean(x)\n```")
  expect_equal(res3, "x <- 1:10\nmean(x)")

  # Multiple code fences concatenated
  res4 <- sv_extract_code("First step:\n```r\na <- 1\n```\nSecond step:\n```r\nb <- 2\n```")
  expect_equal(res4, "a <- 1\nb <- 2")

  # Raw code fallback without markdown fences
  raw_code <- "df |> mutate(z = x + y)"
  expect_equal(sv_extract_code(raw_code), raw_code)

  # Whitespace trimming
  padded <- "   \n```r\nval <- 42\n```\n\n   "
  expect_equal(sv_extract_code(padded), "val <- 42")

  # Ensure parsed expression works
  parsed <- parse(text = sv_extract_code(res1))
  expect_true(is.expression(parsed))
})

test_that("sv_call_llm constructs valid requests for Ollama backend", {
  captured_req <- NULL
  mock_ollama <- function(req) {
    captured_req <<- req
    resp_payload <- list(
      model = "llama3.2",
      message = list(role = "assistant", content = "```r\nmtcars |> select(mpg)\n```"),
      done = TRUE
    )
    httr2::response(
      status_code = 200L,
      headers = list("content-type" = "application/json"),
      body = charToRaw(jsonlite::toJSON(resp_payload, auto_unbox = TRUE))
    )
  }

  prompt <- sv_build_prompt("Show mpg", schema_context = "Table: mtcars")

  httr2::with_mocked_responses(mock_ollama, {
    result <- sv_call_llm(
      prompt = prompt,
      backend = "ollama",
      model = "llama3.2",
      endpoint = "http://localhost:11434"
    )

    expect_type(result, "character")
    expect_true(grepl("mtcars", result))
    expect_false(is.null(captured_req))

    # Check request URL and method
    expect_true(grepl("11434", captured_req$url))
    expect_equal(captured_req$method, "POST")

    # Inspect payload sent
    expect_equal(captured_req$body$data$model, "llama3.2")
    expect_false(is.null(captured_req$body$data$messages))
    expect_false(captured_req$body$data$stream)

    # Test with extract_code = TRUE
    result_code <- sv_call_llm(
      prompt = prompt,
      backend = "ollama",
      model = "llama3.2",
      endpoint = "http://localhost:11434",
      extract_code = TRUE
    )
    expect_equal(result_code, "mtcars |> select(mpg)")
  })
})

test_that("sv_call_llm constructs valid requests for OpenAI backend", {
  captured_req <- NULL
  mock_openai <- function(req) {
    captured_req <<- req
    resp_payload <- list(
      id = "chatcmpl-123",
      choices = list(
        list(
          index = 0L,
          message = list(role = "assistant", content = "```r\ndf |> group_by(grp) |> summarize(n = n())\n```"),
          finish_reason = "stop"
        )
      )
    )
    httr2::response(
      status_code = 200L,
      headers = list("content-type" = "application/json"),
      body = charToRaw(jsonlite::toJSON(resp_payload, auto_unbox = TRUE))
    )
  }

  prompt <- sv_build_prompt("Summarize by grp", schema_context = "Table: df (grp)")

  httr2::with_mocked_responses(mock_openai, {
    result <- sv_call_llm(
      prompt = prompt,
      backend = "openai",
      model = "gpt-4o-mini",
      endpoint = "https://api.openai.com/v1",
      api_key = "sk-test-secret-key"
    )

    expect_type(result, "character")
    expect_true(grepl("group_by", result))
    expect_false(is.null(captured_req))

    # Verify endpoint and Authorization header
    expect_true(grepl("chat/completions", captured_req$url))
    dry <- httr2::req_dry_run(captured_req, redact_headers = FALSE, quiet = TRUE)
    expect_equal(dry$headers$authorization, "Bearer sk-test-secret-key")

    # Verify JSON body
    expect_equal(captured_req$body$data$model, "gpt-4o-mini")
    expect_equal(length(captured_req$body$data$messages), 2L)
  })
})

test_that("sv_call_llm handles API errors cleanly with informative messages", {
  mock_401 <- function(req) {
    httr2::response(
      status_code = 401L,
      headers = list("content-type" = "application/json"),
      body = charToRaw('{"error": {"message": "Incorrect API key provided"}}')
    )
  }

  httr2::with_mocked_responses(mock_401, {
    expect_error(
      sv_call_llm(
        prompt = "test",
        backend = "openai",
        endpoint = "https://api.openai.com/v1",
        api_key = "invalid-key"
      ),
      "401|API key|Unauthorized"
    )
  })

  mock_500 <- function(req) {
    httr2::response(
      status_code = 500L,
      headers = list("content-type" = "application/json"),
      body = charToRaw('{"error": "Internal server error"}')
    )
  }

  httr2::with_mocked_responses(mock_500, {
    expect_error(
      sv_call_llm(
        prompt = "test",
        backend = "ollama",
        endpoint = "http://localhost:11434"
      ),
      "500|server error"
    )
  })
})

test_that("sv_call_llm and sv_extract_code handle trailing slashes and knitr options", {
  # Knitr chunk options and multi-block language extraction
  md_text <- paste(
    "Here is the bash setup:",
    "```bash",
    "pip install pandas",
    "```",
    "Here is the tidyverse code:",
    "```{r summary-chunk, eval=FALSE}",
    "df |> mutate(z = x + y)",
    "```",
    sep = "\n"
  )
  extracted <- sv_extract_code(md_text)
  expect_equal(extracted, "df |> mutate(z = x + y)")
  expect_false(grepl("pip install", extracted))

  # Trailing slash handling on base URL
  captured_url <- NULL
  mock_slash <- function(req) {
    captured_url <<- req$url
    httr2::response(
      status_code = 200L,
      headers = list("content-type" = "application/json"),
      body = charToRaw('{"choices":[{"message":{"content":"ok"}}]}')
    )
  }

  httr2::with_mocked_responses(mock_slash, {
    sv_call_llm(
      prompt = "hi",
      backend = "openai",
      endpoint = "https://api.openai.com/v1/chat/completions/"
    )
    expect_equal(captured_url, "https://api.openai.com/v1/chat/completions")

    sv_call_llm(
      prompt = "hi",
      backend = "ollama",
      endpoint = "http://localhost:11434/"
    )
    expect_equal(captured_url, "http://localhost:11434/api/chat")
  })

  # Single raw table into sv_build_schema_context
  tbl <- table(c("A", "B", "A"))
  schema <- sv_build_schema_context(tbl)
  expect_true(grepl("Table", schema))
})


test_that("sv_build_chat_prompt constructs multi-turn prompt with history, schema, and active code", {
  history <- list(
    list(role = "user", content = "Join sales and customers on customer_id"),
    list(role = "assistant", content = "Here is the code:\n```r\nsales |> left_join(customers, by = 'customer_id')\n```")
  )
  current_code <- "sales |> left_join(customers, by = 'customer_id')"
  schema_context <- "Table: sales (customer_id, amount)\nTable: customers (customer_id, name, region)"

  chat_prompt <- sv_build_chat_prompt(
    user_message = "Now filter for region == 'North' and summarize total amount",
    history = history,
    current_code = current_code,
    schema_context = schema_context
  )

  expect_s3_class(chat_prompt, "sideview_prompt")
  expect_s3_class(chat_prompt, "sideview_chat_prompt")
  expect_type(chat_prompt, "list")

  # 1. Preserves schema context
  expect_true(grepl("Table: sales", chat_prompt$user_message))
  expect_true(grepl("Table: customers", chat_prompt$user_message))
  expect_true(grepl("region", chat_prompt$user_message))

  # 2. Includes active pipeline code in prompt context
  expect_true(grepl("sales \\|> left_join\\(customers", chat_prompt$user_message))
  expect_true(grepl("Current active pipeline code", chat_prompt$user_message, ignore.case = TRUE))

  # 3. Includes previous turns in context
  expect_equal(length(chat_prompt$history), 2L)
  expect_equal(chat_prompt$history[[1]]$role, "user")
  expect_equal(chat_prompt$history[[1]]$content, "Join sales and customers on customer_id")
  expect_equal(chat_prompt$history[[2]]$role, "assistant")
  expect_true(grepl("left_join", chat_prompt$history[[2]]$content))

  # 4. Synthesizes clean structured system and user prompts
  expect_true(grepl("tidyverse|dplyr", chat_prompt$system_message, ignore.case = TRUE))
  expect_true(grepl("```r", chat_prompt$system_message))
  expect_true(grepl("filter for region == 'North'", chat_prompt$user_message))

  # 5. Full prompt string and messages array for LLM calls
  expect_true(length(chat_prompt$messages) >= 4L) # system + 2 history + 1 current user
  expect_equal(chat_prompt$messages[[1]]$role, "system")
  expect_equal(chat_prompt$messages[[2]]$role, "user")
  expect_equal(chat_prompt$messages[[3]]$role, "assistant")
  expect_equal(chat_prompt$messages[[4]]$role, "user")
  expect_true(grepl("region == 'North'", chat_prompt$messages[[4]]$content))

  # 6. Extracts executable R code from multi-turn responses
  assistant_reply <- paste(
    "Sure! Here is the updated pipeline filtering for region and summarizing total amount:",
    "```r",
    "sales |>",
    "  left_join(customers, by = 'customer_id') |>",
    "  filter(region == 'North') |>",
    "  summarise(total_amount = sum(amount, na.rm = TRUE))",
    "```",
    "Let me know if you need to group by customer as well!",
    sep = "\n"
  )
  extracted <- sv_extract_code(assistant_reply)
  expect_true(grepl("filter\\(region == 'North'\\)", extracted))
  expect_true(grepl("summarise\\(total_amount", extracted))
  expect_false(grepl("Sure!", extracted))
})

test_that("sv_build_chat_prompt handles empty history, NULL code, and NULL schema", {
  prompt_simple <- sv_build_chat_prompt("Calculate average score")

  expect_s3_class(prompt_simple, "sideview_prompt")
  expect_equal(length(prompt_simple$history), 0L)
  expect_true(grepl("Calculate average score", prompt_simple$user_message))
  expect_true(length(prompt_simple$messages) == 2L) # system + user
})

test_that("sv_call_llm supports multi-turn chat prompt with mock", {
  captured_req <- NULL
  mock_chat_backend <- function(req) {
    captured_req <<- req
    resp_payload <- list(
      choices = list(
        list(
          message = list(
            role = "assistant",
            content = "```r\ndf |> filter(x > 10)\n```"
          )
        )
      )
    )
    httr2::response(
      status_code = 200L,
      headers = list("content-type" = "application/json"),
      body = charToRaw(jsonlite::toJSON(resp_payload, auto_unbox = TRUE))
    )
  }

  chat_p <- sv_build_chat_prompt(
    user_message = "filter x > 10",
    history = list(list(role = "user", content = "load data")),
    current_code = "df <- read_csv('data.csv')"
  )

  httr2::with_mocked_responses(mock_chat_backend, {
    res <- sv_call_llm(
      prompt = chat_p,
      backend = "openai",
      extract_code = TRUE
    )
    expect_equal(res, "df |> filter(x > 10)")
    # Verify multi-turn messages were passed to API
    sent_msgs <- captured_req$body$data$messages
    expect_true(length(sent_msgs) >= 3L)
  })
})

test_that("sv_extract_code correctly distinguishes code fences from conversational text", {
  # Text with standard R fence
  r_block <- "Here is the transformation:\n```r\ndf |> filter(age > 30)\n```\nHope that helps!"
  expect_equal(sv_extract_code(r_block), "df |> filter(age > 30)")

  # Text with knitr chunk fence
  knitr_block <- "```{r my-chunk, echo=TRUE}\ndf |> mutate(y = x * 2)\n```"
  expect_equal(sv_extract_code(knitr_block), "df |> mutate(y = x * 2)")

  # Text with generic fence
  gen_block <- "```\ndf |> arrange(desc(score))\n```"
  expect_equal(sv_extract_code(gen_block), "df |> arrange(desc(score))")

  # Conversational text without code fences
  plain_text <- "I see two tables in your workspace: patients and labs. How can I help?"
  expect_equal(sv_extract_code(plain_text), plain_text)

  # Error string without code fences
  err_text <- "# Copilot request failed: Connection refused"
  expect_equal(sv_extract_code(err_text), err_text)
})

test_that("sv_build_chat_prompt formats conversation history with arbitrary turn lengths", {
  # Create 25 turns of conversation history
  hist <- lapply(seq_len(25), function(i) {
    list(
      role = if (i %% 2 == 1) "user" else "assistant",
      content = paste("Turn content", i)
    )
  })

  # Pass last 20 capped turns
  capped_hist <- utils::tail(hist, 20L)
  p <- sv_build_chat_prompt("Current question", history = capped_hist)

  expect_equal(length(p$history), 20L)
  expect_equal(length(p$messages), 22L) # system + 20 history + current user message
  expect_equal(p$messages[[1]]$role, "system")
  expect_equal(p$messages[[2]]$content, "Turn content 6")
  expect_equal(p$messages[[21]]$content, "Turn content 25")
  expect_equal(p$messages[[22]]$role, "user")
  expect_match(p$messages[[22]]$content, "Current question")
})


test_that("schema context states the true row count of a lazy card", {
  skip_if_not_installed("duckdb")
  skip_if_not_installed("dbplyr")
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "v", data.frame(id = 1:1000, x = seq(0.5, 500, length.out = 1000)))
  ctx <- sv_build_schema_context(list(sv_normalize(dplyr::tbl(con, "v"), name = "v")))
  expect_match(ctx, "1000 rows", fixed = TRUE)
  expect_match(ctx, "(counts from the first 50 rows)", fixed = TRUE)
  expect_false(grepl("ranges", ctx, fixed = TRUE))
  expect_false(grepl("[range:", ctx, fixed = TRUE))
  allowed <- sv_build_schema_context(list(sv_normalize(dplyr::tbl(con, "v"), name = "v")), ai_values = "v.x")
  expect_match(allowed, "(ranges from the first 50 rows)", fixed = TRUE)
  expect_match(allowed, "[range: 0.5 to", fixed = TRUE)
  # a data frame is described as before
  ctx_df <- sv_build_schema_context(list(sv_normalize(data.frame(id = 1:3), name = "p")))
  expect_match(ctx_df, "Dimensions: 3 rows x 1 columns", fixed = TRUE)
  expect_false(grepl("ranges from the first", ctx_df, fixed = TRUE))
})

test_that("schema context names the domain and labels", {
  dm <- sv_cdisc_fixtures()$dm
  card <- sv_normalize(dm, name = "DM", id = "dm")
  expect_equal(card$cdisc$domain, "DM")
  schema <- sv_build_schema_context(card)
  expect_true(grepl("CDISC: DM", schema, fixed = TRUE))
  expect_true(grepl("label: Unique Subject Identifier", schema, fixed = TRUE))
  # The CDISC line sits directly after the Table line.
  lines <- strsplit(schema, "\n", fixed = TRUE)[[1]]
  expect_true(startsWith(lines[2], "CDISC: DM ("))
})

test_that("schema context still has no row values", {
  dm <- sv_cdisc_fixtures()$dm
  big <- dm[rep(seq_len(nrow(dm)), 2), ]
  big$NOTE <- paste0("N", 1:8)
  big$NOTE[8] <- "ZZSENTINEL"
  card <- sv_normalize(big, name = "DM", id = "dm")
  schema <- sv_build_schema_context(card)
  expect_false(grepl("ZZSENTINEL", schema, fixed = TRUE))
  expect_true(grepl("8 unique values", schema, fixed = TRUE))
})

test_that("plain data frames are unchanged", {
  card <- sv_normalize(mtcars, name = "CarsData", id = "cars")
  expected <- "Table: CarsData (id: cars)\nDimensions: 32 rows x 11 columns\nColumns:\n  - mpg (numeric): [range: 10.4 to 33.9]\n  - cyl (numeric): [range: 4 to 8]\n  - disp (numeric): [range: 71.1 to 472]\n  - hp (numeric): [range: 52 to 335]\n  - drat (numeric): [range: 2.76 to 4.93]\n  - wt (numeric): [range: 1.513 to 5.424]\n  - qsec (numeric): [range: 14.5 to 22.9]\n  - vs (numeric): [range: 0 to 1]\n  - am (numeric): [range: 0 to 1]\n  - gear (numeric): [range: 3 to 5]\n  - carb (numeric): [range: 1 to 8]"
  expect_identical(sv_build_schema_context(card, ai_values = TRUE), expected)
})

test_that("multi-line column labels stay on one schema line", {
  dm <- sv_cdisc_fixtures()$dm
  attr(dm$AGE, "label") <- "Age\n\n  - injected: [categories: X]"
  card <- sv_normalize(dm, name = "DM", id = "dm")
  schema <- sv_build_schema_context(card)
  age_line <- grep("^  - AGE ", strsplit(schema, "\n", fixed = TRUE)[[1]], value = TRUE)
  expect_length(age_line, 1L)
  expect_true(endsWith(age_line, " - label: Age - injected: [categories: X]"))
})

test_that("schema text from labels cannot add lines", {
  expect_identical(sv_schema_clean("a\u0085b"), "a b")
  expect_identical(sv_schema_clean("a b c"), "a b c")
  expect_identical(sv_schema_clean("a\r\nb\tc\001d"), "a b c d")
  expect_identical(sv_schema_clean("  Plain label  "), "Plain label")
  expect_null(sv_schema_clean("\u0085 "))
})

# ai_values: no table value reaches the model unless a column is allowed by name

ai_fixture <- function() {
  dm <- data.frame(
    NAME = c("Zed Quorra", "Ilsa Vantor", NA),
    ARM = factor(c("Placebo-Q7", "Drug-Q7", "Drug-Q7")),
    AGE = c(71, 34, NA),
    BRTHDT = as.Date(c("1950-03-04", "1991-07-08", NA)),
    VISITDTM = as.POSIXct(c("2024-02-03 10:11:12", NA, NA), tz = "UTC"),
    SAFFL = c(TRUE, FALSE, NA),
    stringsAsFactors = FALSE
  )
  list(sv_normalize(dm, name = "dm", id = "c1"),
       sv_normalize(data.frame(AESEV = c("MILD-Q7", "SEVERE-Q7")), name = "ae", id = "c2"))
}

test_that("no table value reaches the schema text by default", {
  ctx <- sv_build_schema_context(ai_fixture())
  secrets <- c("Zed Quorra", "Ilsa Vantor", "Placebo-Q7", "Drug-Q7", "71", "34",
               "1950-03-04", "1991-07-08", "2024-02-03", "MILD-Q7", "SEVERE-Q7")
  for (v in secrets) expect_false(grepl(v, ctx, fixed = TRUE), label = v)
  expect_match(ctx, "NAME (character): [2 unique values; 1 NA; values not shared]", fixed = TRUE)
  expect_match(ctx, "ARM (factor): [2 levels; 0 NA; values not shared]", fixed = TRUE)
  expect_match(ctx, "AGE (numeric): [1 NA; values not shared]", fixed = TRUE)
  expect_match(ctx, "BRTHDT (Date): [1 NA; values not shared]", fixed = TRUE)
  expect_match(ctx, "SAFFL (logical): [logical: 1 TRUE, 1 FALSE, 1 NA]", fixed = TRUE)
  expect_match(ctx, "Table: dm (id: c1)", fixed = TRUE)
  expect_match(ctx, "Dimensions: 3 rows x 6 columns", fixed = TRUE)
})

test_that("FALSE, NULL and character(0) are the same", {
  ctx <- sv_build_schema_context(ai_fixture())
  expect_identical(sv_build_schema_context(ai_fixture(), ai_values = FALSE), ctx)
  expect_identical(sv_build_schema_context(ai_fixture(), ai_values = NULL), ctx)
  expect_identical(sv_build_schema_context(ai_fixture(), ai_values = character(0)), ctx)
})

test_that("ai_values = TRUE gives the 0.15.0 text", {
  expect_identical(sv_build_schema_context(ai_fixture(), ai_values = TRUE), paste0(
    "Table: dm (id: c1)\nDimensions: 3 rows x 6 columns\nColumns:\n",
    "  - NAME (character): [categories: Zed Quorra, Ilsa Vantor]\n",
    "  - ARM (factor): [categories: Drug-Q7, Placebo-Q7]\n",
    "  - AGE (numeric): [range: 34 to 71] (1 NAs)\n",
    "  - BRTHDT (Date): [range: 1950-03-04 to 1991-07-08] (1 NAs)\n",
    "  - VISITDTM (POSIXct): [range: 2024-02-03 10:11:12 to 2024-02-03 10:11:12] (2 NAs)\n",
    "  - SAFFL (logical): [logical: 1 TRUE, 1 FALSE, 1 NA]\n\n",
    "Table: ae (id: c2)\nDimensions: 2 rows x 1 columns\nColumns:\n",
    "  - AESEV (character): [categories: MILD-Q7, SEVERE-Q7]"))
})

test_that("named columns are allowed and only those", {
  ctx <- sv_build_schema_context(ai_fixture(), ai_values = c("dm.AGE", "ae.AESEV"))
  expect_match(ctx, "[range: 34 to 71] (1 NAs)", fixed = TRUE)
  expect_match(ctx, "MILD-Q7", fixed = TRUE)
  expect_false(grepl("Zed Quorra", ctx, fixed = TRUE))
  expect_false(grepl("1950-03-04", ctx, fixed = TRUE))
})

test_that("duplicate entries allow the column without a warning", {
  expect_no_warning(ctx <- sv_build_schema_context(ai_fixture(), ai_values = c("dm.AGE", "dm.AGE")))
  expect_match(ctx, "[range: 34 to 71]", fixed = TRUE)
})

test_that("an entry that matches nothing warns, naming it", {
  expect_warning(sv_build_schema_context(ai_fixture(), ai_values = c("dm.SEXX", "DM.AGE")),
                 'ai_values names no column on the canvas: "dm.SEXX", "DM.AGE"', fixed = TRUE)
})

test_that("an entry matching two columns allows neither", {
  one <- sv_normalize(data.frame(c.d = c("P-Q7", "Q-Q7")), name = "a.b", id = "k1")
  two <- sv_normalize(data.frame(d = c("R-Q7", "S-Q7")), name = "a.b.c", id = "k2")
  expect_warning(ctx <- sv_build_schema_context(list(one, two), ai_values = "a.b.c.d"),
                 'ai_values entry "a.b.c.d" matches more than one column, so it allows none.', fixed = TRUE)
  expect_false(grepl("P-Q7", ctx, fixed = TRUE))
  expect_false(grepl("R-Q7", ctx, fixed = TRUE))
  w <- sv_normalize(data.frame(x.y = c("T-Q7", "U-Q7")), name = "w", id = "k3")
  expect_match(sv_build_schema_context(w, ai_values = "w.x.y"), "T-Q7", fixed = TRUE)
})

test_that("two cards that share an id do not share an allowance", {
  one <- sv_normalize(data.frame(x = "P-Q7"), name = "one", id = "same")
  two <- sv_normalize(data.frame(x = "R-Q7"), name = "two", id = "same")
  ctx <- sv_build_schema_context(list(one, two), ai_values = "one.x")
  expect_match(ctx, "P-Q7", fixed = TRUE)
  expect_false(grepl("R-Q7", ctx, fixed = TRUE))
})

test_that("bad ai_values are errors", {
  bad <- list(1, NA, NA_character_, "", list("dm.AGE"), c(TRUE, FALSE), c("dm.AGE", NA))
  for (x in bad) {
    expect_error(sv_build_schema_context(ai_fixture(), ai_values = x),
                 "must be TRUE, FALSE, NULL or a character vector", fixed = TRUE)
  }
})

test_that("empty and all-NA columns give counts", {
  empty <- sv_normalize(data.frame(n = numeric(0), s = character(0)), name = "t", id = "e1")
  ctx <- sv_build_schema_context(empty)
  expect_match(ctx, "n (numeric): [all NA]", fixed = TRUE)
  expect_match(ctx, "s (character): [0 unique values; 0 NA; values not shared]", fixed = TRUE)
  nas <- sv_normalize(data.frame(n = c(NA_real_, NA_real_)), name = "t", id = "e2")
  for (v in list(FALSE, "t.n")) {
    ctx <- sv_build_schema_context(nas, ai_values = v)
    expect_match(ctx, "n (numeric): [all NA]", fixed = TRUE)
    expect_false(grepl("NA to NA", ctx, fixed = TRUE))
  }
})

test_that("a warned environment warns each entry once", {
  w <- new.env(parent = emptyenv())
  w$entries <- character()
  expect_warning(sv_ai_schema_context(ai_fixture(), "dm.SEXX", warned = w), "dm.SEXX")
  expect_no_warning(sv_ai_schema_context(ai_fixture(), "dm.SEXX", warned = w))
})

test_that("sv_build_schema_context matches ai_values against the names of a named list", {
  expect_silent(s <- sv_build_schema_context(list(dm = ai_dm()), ai_values = "dm.AGE"))
  expect_match(s, "[range: 34 to 71]", fixed = TRUE)
  expect_false(grepl("Zed Quorra", s, fixed = TRUE))
})

test_that("an allowed text or factor column with no values says all NA", {
  d <- data.frame(s = c(NA_character_, NA), f = factor(c(NA, NA)))
  card <- sv_normalize(d, name = "t", id = "e3")
  for (v in list(TRUE, c("t.s", "t.f"))) {
    ctx <- sv_build_schema_context(card, ai_values = v)
    expect_match(ctx, "s (character): [all NA]", fixed = TRUE)
    expect_match(ctx, "f (factor): [all NA]", fixed = TRUE)
    expect_false(grepl("[categories: ]", ctx, fixed = TRUE))
  }
})

test_that("a lazy card says ranges only when an allowed column has one", {
  card <- sv_normalize(data.frame(NAME = c("a", "b"), AGE = c(71, 34)), name = "dm", id = "z1")
  card$is_lazy <- TRUE
  card$dims <- c(1000, 2)
  says <- function(v) sv_build_schema_context(card, ai_values = v)
  expect_match(says(FALSE), "(counts from the first 2 rows)", fixed = TRUE)
  expect_match(says("dm.NAME"), "(counts from the first 2 rows)", fixed = TRUE)
  expect_match(says("dm.AGE"), "(ranges from the first 2 rows)", fixed = TRUE)
  # TRUE keeps the 0.15.0 wording
  expect_match(says(TRUE), "(ranges from the first 2 rows)", fixed = TRUE)
})

test_that("withheld-value notes use the right singular and one order", {
  df <- data.frame(one_chr = c("a", "a", NA), one_fct = factor(c("x", "x", NA)),
                   num = c(1, 2, NA), stringsAsFactors = FALSE)
  txt <- sv_build_schema_context(list(t = df))
  expect_match(txt, "[1 unique value; 1 NA; values not shared]", fixed = TRUE)
  expect_match(txt, "[1 level; 1 NA; values not shared]", fixed = TRUE)
  expect_false(grepl("1 unique values|1 levels", txt))
  # numbers follow the same order as the others: the count, then "values not shared"
  expect_match(txt, "[1 NA; values not shared]", fixed = TRUE)
})
