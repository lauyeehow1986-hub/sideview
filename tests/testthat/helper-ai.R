# An llm_fn that records what it was sent, and a table whose values are easy to spot.
ai_capture <- function() {
  env <- new.env()
  env$prompts <- list()
  env$fn <- function(prompt, ...) {
    env$prompts[[length(env$prompts) + 1L]] <- paste(unlist(prompt), collapse = "\n")
    "x <- 1"
  }
  env
}

ai_dm <- function() {
  data.frame(NAME = c("Zed Quorra", "Ilsa Vantor"), AGE = c(71, 34), stringsAsFactors = FALSE)
}
