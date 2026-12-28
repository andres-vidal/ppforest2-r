#' Return `a`, or `b` when `a` is `NULL`.
#'
#' Package-private, so the package does not depend on rlang for it.
#' @srrstats {G1.4a} Internal functions are documented in roxygen2 blocks that
#'   end in `@noRd`.
#' @noRd
`%||%` <- function(a, b) if (is.null(a)) b else a


#' Resolve strategy objects vs shortcut params into strategy objects.
#'
#' When shortcut params are used (lambda, n_vars, p_vars), builds the
#' corresponding strategy objects. When explicit strategy objects are
#' provided, validates and forwards them. Errors if both APIs are mixed.
#'
#' When n_features is provided, p_vars is resolved to n_vars and the
#' upper bound (n_vars <= n_features) is validated for uniform variable selection.
#'
#' @param pp A pp_strategy object or NULL.
#' @param lambda Shortcut for PDA lambda (caller must pass missing() result).
#' @param lambda_missing TRUE if lambda was not explicitly passed by the user.
#' @param vars A vars_strategy object or NULL.
#' @param n_vars Shortcut for number of variables.
#' @param n_vars_missing TRUE if n_vars was not explicitly passed by the user.
#' @param p_vars Shortcut for proportion of variables.
#' @param p_vars_missing TRUE if p_vars was not explicitly passed by the user.
#' @param cutpoint A cutpoint_strategy object or NULL.
#' @param stop A stop_strategy object or NULL.
#' @param binarize A binarize_strategy object or NULL.
#' @param grouping A grouping_strategy object or NULL.
#' @param leaf A leaf_strategy object or NULL.
#' @param default_vars The default variable selection strategy when none is specified.
#' @param n_features Number of features, used to resolve p_vars and validate
#'   n_vars upper bound. NULL if not yet known.
#' @return A list with resolved strategy objects.
#' @noRd
resolve_strategies <- function(
  pp,
  lambda,
  lambda_missing,
  vars = NULL,
  n_vars = NULL,
  n_vars_missing = TRUE,
  p_vars = NULL,
  p_vars_missing = TRUE,
  cutpoint = NULL,
  stop = NULL,
  binarize = NULL,
  grouping = NULL,
  leaf = NULL,
  default_vars = vars_all(),
  n_features = NULL) {
  if (!is.null(pp) && !lambda_missing)
    stop("Cannot use `pp` together with `lambda`. Use one API or the other.")

  if (!is.null(vars) && (!n_vars_missing || !p_vars_missing))
    stop("Cannot use `vars` together with `n_vars`/`p_vars`. Use one API or the other.")

  if (!is.null(pp) && !inherits(pp, "pp_strategy"))
    stop("`pp` must be a pp_strategy object (e.g., pp_pda()).")

  if (!is.null(vars) && !inherits(vars, "vars_strategy"))
    stop("`vars` must be a vars_strategy object (e.g., vars_uniform() or vars_all()).")

  if (!is.null(cutpoint) && !inherits(cutpoint, "cutpoint_strategy"))
    stop("`cutpoint` must be a cutpoint_strategy object (e.g., cutpoint_mean_of_means()).")

  if (!is.null(stop) && !inherits(stop, "stop_strategy"))
    stop("`stop` must be a stop_strategy object (e.g., stop_pure_node()).")

  if (!is.null(binarize) && !inherits(binarize, "binarize_strategy"))
    stop("`binarize` must be a binarize_strategy object (e.g., binarize_largest_gap()).")

  if (!is.null(grouping) && !inherits(grouping, "grouping_strategy"))
    stop("`grouping` must be a grouping_strategy object (e.g., grouping_by_label()).")

  if (!is.null(leaf) && !inherits(leaf, "leaf_strategy"))
    stop("`leaf` must be a leaf_strategy object (e.g., leaf_majority_vote()).")

  # PP strategy
  if (is.null(pp))
    pp <- pp_pda(lambda)

  # Variable selection strategy
  if (is.null(vars)) {
    if (!is.null(n_vars) || !is.null(p_vars)) {
      vars <- vars_uniform(n_vars = n_vars, p_vars = p_vars)
    } else {
      vars <- default_vars
    }
  }

  # Resolve p_vars to count now that we know the number of features
  if (!is.null(n_features) && vars$name == "uniform") {
    if (!is.null(vars$p_vars)) {
      # Shared C++ core logic (banker's rounding + clamp to >= 1) so R and the
      # CLI resolve identical counts for the same proportion.
      vars$count <- ppforest2_proportion_to_count(vars$p_vars, n_features)
      vars$p_vars <- NULL
    }
    if (is.null(vars$count)) {
      vars$count <- n_features
    }
    if (vars$count > n_features) {
      stop("`n_vars` must be an integer between 1 and the number of features (", n_features, ").")
    }
  }

  # Strategy defaults (cutpoint, stop, binarize, grouping, leaf) are
  # resolved by `TrainingSpec::Builder::apply_defaults()` on the C++ side
  # — the single source of truth for mode-aware defaults. Anything left
  # `NULL` here is dropped from the training-spec list passed to C++,
  # and the Builder fills it in at `make()` time. R-side resolution
  # remains responsible only for parsing user-facing shortcuts (lambda,
  # n_vars, p_vars) and validating user-supplied strategy objects.

  list(
    pp = pp,
    vars = vars,
    cutpoint = cutpoint,
    stop = stop,
    binarize = binarize,
    grouping = grouping,
    leaf = leaf)
}

#' Print the strategies of a training specification, with their parameters.
#' @noRd
print_training_spec <- function(spec) {
  section_labels <- c(
    pp = "pp method", vars = "vars method", cutpoint = "cutpoint method",
    stop = "stop rule", binarize = "binarize method", grouping = "grouping method",
    leaf = "leaf method")
  for (section in c("pp", "vars", "cutpoint", "stop", "binarize", "grouping", "leaf")) {
    s <- spec[[section]]
    if (is.null(s)) next
    display <- if (!is.null(s$display_name)) s$display_name else s$name
    params <- s[!names(s) %in% c("name", "display_name")]
    if (length(params) == 0) {
      cat(section_labels[[section]], ": ", display, "\n", sep = "")
    } else {
      param_str <- paste(names(params), params, sep = "=", collapse = ", ")
      cat(section_labels[[section]], ": ", display, " (", param_str, ")\n", sep = "")
    }
  }
  cat("\n")
}

#' Format an error rate as a percentage.
#'
#' A rate of `NA` means there was nothing to compute it from (an empty matrix,
#' or a class with no observations); it is printed as "-", as the CLI does.
#' @noRd
format_error_rate <- function(rate, digits) {
  if (is.na(rate)) "-" else sprintf(paste0("%.", digits, "f%%"), rate * 100)
}

#' Classification metrics reporting mirrors the C++ presentation layer
#' (`print_metrics_block` in `io/Presentation.cpp`): the overall error rate on
#' its own line, then the confusion matrix carrying a per-class error column.
#' The quantities, their order, and their precision match, so an R summary and
#' a CLI summary of the same model read the same. Changing one side means
#' changing the other.
#'
#' `label` prefixes both headings ("Training", "OOB"); an empty label yields
#' the bare "Error:" / "Confusion Matrix:" headings.
#' @noRd
print_metrics_block <- function(preds, actual, label) {
  counts <- unclass(table(Actual = actual, Predicted = preds))
  titled <- function(heading) if (nzchar(label)) paste(label, heading) else heading

  total <- sum(counts)
  overall_error <- if (total > 0) 1 - sum(diag(counts)) / total else NA_real_

  cat(titled("Error:"), " ", format_error_rate(overall_error, 2), "\n", sep = "")
  cat(titled("Confusion Matrix:"), "\n\n", sep = "")

  # Rows are actual classes, so the per-row rate is the share of a class's
  # observations that were predicted as something else.
  row_totals  <- rowSums(counts)
  group_error <- ifelse(row_totals > 0, 1 - diag(counts) / row_totals, NA_real_)

  display <- cbind(
    format(counts),
    Error = vapply(group_error, format_error_rate, character(1), digits = 1))
  names(dimnames(display)) <- names(dimnames(counts))

  print(display, quote = FALSE, right = TRUE)
}

#' Print the error rate and confusion matrix of class predictions against the training labels.
#' @noRd
print_confusion_matrix <- function(raw_preds, model, label = "Training") {
  preds <- factor(model$groups[raw_preds], levels = model$groups)
  actual <- factor(model$groups[model$y], levels = model$groups)
  print_metrics_block(preds, actual, label)
}

#' Print the OOB error rate and confusion matrix of a forest.
#'
#' Observations without an OOB tree have no OOB prediction and are left out.
#' @noRd
print_oob_confusion_matrix <- function(model) {
  # `oob_predictions()` is the lazy accessor; returns a factor with `NA` for
  # observations with no OOB tree. Those rows carry no OOB information, so
  # they are excluded from the matrix — as they are in the C++ OOB metrics.
  oob_preds <- oob_predictions(model)
  oob_mask  <- !is.na(oob_preds)
  preds     <- oob_preds[oob_mask]
  actual    <- factor(model$groups[model$y[oob_mask]], levels = model$groups)
  print_metrics_block(preds, actual, "OOB")
}

#' Convert the `new_data` passed to `predict()` to a checked feature matrix.
#'
#' A data frame goes through the model's formula, without its response, so it
#' does not need the response column. A matrix is used as is, which is what
#' `fitted()` relies on to predict on `model$x`.
#'
#' @srrstats {G2.13, G2.15} Missing values in `new_data` are an error, and the
#'   formula interface uses `na.action = na.pass` so that rows with missing
#'   values are rejected rather than dropped before the check.
#' @srrstats {G2.16} Infinite values in `new_data` are an error.
#' @noRd
process_predict_arguments <- function(object, new_data, ...) {
  if (is.null(new_data)) {
    new_data <- list(...)[[1]]
  }

  # A data frame goes through the model's formula, without its response, so
  # it does not need to contain the response column. A matrix is used as is,
  # which is what `fitted()` relies on to predict on `model$x`.
  if (!is.null(object$formula) && is.data.frame(new_data)) {
    predictors <- stats::delete.response(stats::terms(object$formula))
    frame <- stats::model.frame(predictors, new_data, na.action = stats::na.pass)
    new_data <- stats::model.matrix(predictors, frame)
  }

  x <- as.matrix(new_data)
  check_new_data(x, n_model_features(object))
  x
}

#' Per-feature standard deviations used to scale variable importance.
#'
#' @srrstats {G3.0} A constant column has a standard deviation of zero up to
#'   rounding error, so it is detected with a tolerance relative to the column's
#'   magnitude rather than by comparing with zero; it gets a scale of 1 so its
#'   coefficient is reported unscaled. `summary()` compares the scales with 1
#'   using `all.equal()`. The other floating-point equality tests in the package
#'   are exact by construction: `pp_pda()` labels a user-supplied `lambda` of
#'   exactly 0 as LDA, and the tree structure plot tests whether the range of a
#'   node's projected values, the difference of their maximum and minimum, is zero.
#' @noRd
feature_scale <- function(x) {
  scale <- apply(x, 2, stats::sd)
  tolerance <- sqrt(.Machine$double.eps) * apply(abs(x), 2, max)
  scale[scale <= tolerance] <- 1
  scale
}

#' Check that the `type` argument of `predict()` is a single string.
#'
#' The methods then check which values they support.
#' @srrstats {G2.2, G2.3, G2.3a} `type` must be a single character string, and
#'   each method accepts only its documented values and errors on any other.
#' @srrstats {G2.3b} `type` and `mode` are case-sensitive, as documented in
#'   `pptr()`, `pprf()` and the `predict()` methods.
#' @noRd
check_prediction_type <- function(type) {
  if (!is.character(type) || length(type) != 1L || is.na(type)) {
    stop("`type` must be a single character string.", call. = FALSE)
  }
}

#' Number of features a model was trained on.
#'
#' The columns of the stored training data, or the length of the importance
#' scale vector for a model loaded from JSON without its training data. `NA`
#' when neither is available.
#' @noRd
n_model_features <- function(object) {
  if (!is.null(object$x)) {
    return(ncol(object$x))
  }
  if (!is.null(object$vi$scale)) {
    return(length(object$vi$scale))
  }
  NA_integer_
}

#' Check the feature matrix passed to `predict()`.
#'
#' @srrstats {G2.0} `new_data` must have as many columns as the model has
#'   features.
#' @srrstats {G2.1} `new_data` must be numeric.
#' @noRd
check_new_data <- function(x, n_features) {
  if (!is.numeric(x)) {
    stop("All columns in `new_data` must be numeric.")
  }
  if (!is.na(n_features) && ncol(x) != n_features) {
    stop(
      "`new_data` has ", ncol(x), " columns, but the model was trained on ",
      n_features, " features."
    )
  }
  if (anyNA(x)) {
    stop("`new_data` must not contain NA or NaN values.")
  }
  if (!all(is.finite(x))) {
    stop("`new_data` must contain only finite values (no Inf / -Inf).")
  }
}

#' Reject list columns by name before any conversion.
#'
#' @srrstats {G2.12} List columns cannot become a numeric feature matrix, so
#'   they are rejected with an error that names them, in both interfaces.
#' @noRd
check_no_list_columns <- function(data) {
  list_columns <- names(data)[vapply(data, is.list, logical(1))]
  if (length(list_columns) > 0L) {
    stop(
      "List columns are not supported: ",
      paste0("`", list_columns, "`", collapse = ", "),
      ". Convert them to numeric vectors before training."
    )
  }
}

#' Column of a formula's feature matrix that its other columns determine.
#'
#' Without an intercept, `model.matrix()` gives the first factor of a formula
#' one indicator per level, and these always add up to one.
#'
#' @param x Matrix returned by `model.matrix()`.
#' @param terms Terms of the formula.
#' @return The index of the first indicator of that factor, or `integer(0)`
#'   when the formula has no factors.
#' @noRd
redundant_indicator <- function(x, terms) {
  factors <- names(attr(x, "contrasts"))
  term <- which(attr(terms, "term.labels") %in% factors)
  if (length(term) == 0L) {
    return(integer(0))
  }
  match(term[1], attr(x, "assign"))
}

#' Warn about perfectly collinear features, and about features perfectly
#' collinear with a regression response.
#'
#' Collinear features make the within-group scatter matrix singular, so the
#' LDA index (`lambda = 0`) cannot separate the groups at nodes where they
#' remain collinear. The PDA index (`lambda > 0`) keeps the diagonal of that
#' matrix and is not affected. The scatter is measured around the group means,
#' so the features are centered: one that is another plus a constant, or a set
#' that adds up to a constant, is collinear too. The rank is only checked when
#' there are more observations than features, since with fewer the features are
#' always linearly dependent. Constant features are left out of the check.
#'
#' @param x Numeric feature matrix.
#' @param y Numeric regression response, or `NULL` for classification.
#' @param redundant Index of a column left out of the check among the
#'   features, from `redundant_indicator()`.
#' @srrstats {RE2.4, RE2.4a} Perfect collinearity among the features is
#'   detected from the rank of the centered feature matrix and reported with a
#'   warning. The indicators of a factor, which always add up to one, are
#'   documented instead, under "Input data" in `pptr()`.
#' @srrstats {RE2.4b} A feature perfectly correlated with a regression response
#'   is reported with a warning that names it.
#' @noRd
check_collinearity <- function(x, y = NULL, redundant = integer(0)) {
  varying <- apply(x, 2, function(column) any(column != column[1]))

  checked <- setdiff(which(varying), redundant)
  if (nrow(x) > length(checked) && length(checked) > 1L) {
    rank <- qr(scale(x[, checked, drop = FALSE], scale = FALSE))$rank
    if (rank < length(checked)) {
      warning(
        "Some features are perfectly collinear: ", length(checked) - rank,
        " of them can be computed from the others. With `lambda = 0` (LDA), ",
        "nodes where they remain collinear cannot be split; `lambda > 0` ",
        "(PDA) is not affected.",
        call. = FALSE
      )
    }
  }

  if (!is.null(y) && nrow(x) > 2L && stats::sd(y) > 0) {
    correlation <- rep(0, ncol(x))
    correlation[varying] <- abs(stats::cor(x[, varying, drop = FALSE], y))
    collinear <- correlation > 1 - sqrt(.Machine$double.eps)
    if (any(collinear)) {
      names <- colnames(x)
      if (is.null(names)) names <- paste0("column ", seq_len(ncol(x)))
      warning(
        "Features perfectly collinear with the response: ",
        paste0("`", names[collinear], "`", collapse = ", "), ".",
        call. = FALSE
      )
    }
  }
}

#' Validate the training data and convert it to a feature matrix and response.
#'
#' Accepts the formula interface (`formula` and `data`) or the matrix
#' interface (`x` and `y`), and returns the numeric feature matrix, the
#' response, the class labels and the resolved mode.
#'
#' @srrstats {G2.0, G2.0a} `x` must have one row per value of `y`, at least one
#'   row and column, and at least as many rows as classes. The lengths are
#'   documented under `x` and `y` in `pptr()`.
#' @srrstats {G2.1, G2.1a, G2.4, G2.4b, G2.4d} `x` is converted with
#'   `as.matrix()` and must then be numeric; a classification response is
#'   converted with `factor()`. The accepted types are documented under `x` and
#'   `y` in `pptr()`.
#' @srrstats {G2.3, G2.3a} `mode` must be `NULL` or one of
#'   `"classification"` and `"regression"`.
#' @srrstats {G2.5} A factor response is treated as unordered, with its levels
#'   as the groups in level order, as documented under `y` in `pptr()`.
#' @srrstats {G2.6, G2.7, G2.8, G2.11} Matrices, data frames, tibbles and
#'   numeric vectors are all converted to one numeric matrix before reaching
#'   the C++ core; numeric columns with non-standard classes are accepted.
#' @srrstats {G2.9} No conversion loses information: a character response
#'   becomes a factor with the same labels, and numeric columns keep their
#'   names. Inputs that would need a lossy conversion, such as non-numeric
#'   features, are an error.
#' @srrstats {G2.13, G2.14, G2.14a, G2.15} Missing values in `x` or `y` are an
#'   error. The formula interface uses `na.action = na.pass`, so rows with
#'   missing values reach the check instead of being dropped by the default
#'   `na.omit`, and no computation receives a missing value.
#' @srrstats {G2.16} Infinite values in `x` are an error, and so are infinite
#'   values in a regression response.
#' @noRd
resolve_model_data <- function(formula, data, x, y, mode = NULL) {
  redundant <- integer(0)

  if (!is.null(formula) && !is.null(data)) {
    if (!inherits(formula, "formula")) {
      stop("`formula` must be a formula object.")
    }

    if (!is.data.frame(data)) {
      stop("`data` must be a data frame.")
    }

    formula <- update(formula(terms(formula, data = data)), . ~ . - 1)
    check_no_list_columns(data[intersect(all.vars(formula), names(data))])

    # `na.pass` keeps rows with missing values so that the checks below
    # reject them, instead of the default `na.omit` dropping them silently.
    frame <- model.frame(formula, data, na.action = stats::na.pass)
    y <- model.response(frame)
    x <- model.matrix(formula, frame)
    redundant <- redundant_indicator(x, terms(frame))
  } else if (is.null(x) || is.null(y)) {
    stop("For the matrix interface, both `x` and `y` must be provided.")
  }

  if (is.data.frame(x)) {
    check_no_list_columns(x)
  }

  x <- as.matrix(x)

  if (nrow(x) == 0L) {
    stop("The training data must have at least one observation.")
  }

  if (ncol(x) == 0L) {
    stop("The training data must have at least one feature.")
  }

  if (!is.numeric(x)) {
    stop("All columns in `x` must be numeric.")
  }

  if (anyNA(x)) {
    stop("`x` must not contain NA or NaN values.")
  }

  if (!all(is.finite(x))) {
    stop("`x` must contain only finite values (no Inf / -Inf).")
  }

  # Mode resolution. Three sources of truth, in priority order:
  #
  #   1. Explicit `mode` argument: caller stated their intent. Validate the
  #      response against it — error fast on a real mismatch (e.g. regression
  #      asked for, factor `y` supplied), coerce silently when the response
  #      can satisfy the request (e.g. classification asked for, integer
  #      labels supplied — the common binary-0/1 case).
  #   2. Response type: factor / character → classification, numeric →
  #      regression. The default when `mode` is left `NULL`.
  #
  # Returning the resolved `mode` (alongside the prepared `y` / `groups`)
  # is what the rest of the pipeline keys off: `resolve_strategies(mode = ...)`
  # for default strategies, `ppforest2_train` (which dispatches on `spec$mode`)
  # for the C++ dispatch, and the Rcpp wrap layer for the S3 class.
  if (!is.null(mode)) {
    if (!is.character(mode) || length(mode) != 1L || !mode %in% c("classification", "regression")) {
      stop("`mode` must be either \"classification\" or \"regression\" (or NULL to auto-detect).")
    }
    if (identical(mode, "regression") && is.factor(y)) {
      stop("`mode = \"regression\"` requires a numeric response; got a factor.")
    }
    is_regression <- identical(mode, "regression")
  } else {
    is_regression <- is.numeric(y) && !is.factor(y)
  }

  if (nrow(x) != length(y)) {
    stop("`x` and `y` must have the same number of observations.")
  }

  if (anyNA(y)) {
    stop("`y` must not contain NA or NaN values.")
  }
  if (is_regression && !all(is.finite(y))) {
    stop("`y` must contain only finite values for regression (no Inf / -Inf).")
  }

  check_collinearity(x, if (is_regression) as.numeric(y) else NULL, redundant)

  if (is_regression) {
    return(
      list(
        x = x,
        y = as.matrix(as.numeric(y)),
        groups = character(0),
        formula = formula,
        mode = "regression"
      )
    )
  }

  # Classification path.
  if (!is.factor(y)) {
    y <- factor(y)
  }

  if (nlevels(y) < 2) {
    stop("`y` must have at least 2 groups.")
  }

  if (nrow(x) < nlevels(y)) {
    stop("Not enough observations: need at least as many rows as groups.")
  }

  return(
    list(
      x = x,
      y = as.matrix(as.numeric(y)),
      groups = levels(y),
      formula = formula,
      mode = "classification"
    )
  )
}
