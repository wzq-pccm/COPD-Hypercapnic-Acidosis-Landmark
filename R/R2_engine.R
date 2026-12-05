# Sourceable R2 helpers ONLY; no data import, fitting or bootstrap on source.
# Source this file, then explicitly choose the sensitivity-specific specifications.
suppressPackageStartupMessages({library(dplyr); library(tidyr); library(mice); library(glmnet); library(pROC); library(PRROC)})
model_specs <-
list(M12_L24 = c("age", "female", "m12_ph", "m12_pco2", "m12_hr_median_6_12h", 
"m12_rr_last_by_12h", "m12_spo2_median_6_12h", "m12_gcs_last_by_12h", 
"m12_bun_last_by_12h", "imv_status_12h"), M24_L24 = c("age", 
"female", "m24_ph", "m24_pco2", "m24_hr_median_12_24h", "m24_rr_last_by_24h", 
"m24_spo2_median_12_24h", "m24_gcs_last_by_24h", "m24_bun_last_by_24h", 
"imv_status_24h"))
model_labels <-
c(M12_L24 = "M12-L24 earlier-information model", M24_L24 = "M24-L24 later-information model"
)
binary_predictors <-
c("female", "imv_status_12h", "imv_status_24h")
outcome_var <-
"death_28d_after_landmark"
seed_main <-
20260724L
mice_m <-
20L
mice_maxit <-
10L
mice_donors <-
5L
mice_continuous_method <-
"pmm"
mice_binary_method <-
"logreg"
lambda_choice <-
"lambda.min"
nfolds_final <-
10L
nfolds_bootstrap <-
10L
roc_fpr_grid <-
c(0, 0.0050000000000000001, 0.01, 0.014999999999999999, 0.02, 
0.025000000000000001, 0.029999999999999999, 0.035000000000000003, 
0.040000000000000001, 0.044999999999999998, 0.050000000000000003, 
0.055, 0.059999999999999998, 0.065000000000000002, 0.070000000000000007, 
0.074999999999999997, 0.080000000000000002, 0.085000000000000006, 
0.089999999999999997, 0.095000000000000001, 0.10000000000000001, 
0.105, 0.11, 0.115, 0.12, 0.125, 0.13, 0.13500000000000001, 0.14000000000000001, 
0.14499999999999999, 0.14999999999999999, 0.155, 0.16, 0.16500000000000001, 
0.17000000000000001, 0.17500000000000002, 0.17999999999999999, 
0.185, 0.19, 0.19500000000000001, 0.20000000000000001, 0.20500000000000002, 
0.20999999999999999, 0.215, 0.22, 0.22500000000000001, 0.23000000000000001, 
0.23500000000000001, 0.23999999999999999, 0.245, 0.25, 0.255, 
0.26000000000000001, 0.26500000000000001, 0.27000000000000002, 
0.27500000000000002, 0.28000000000000003, 0.28500000000000003, 
0.28999999999999998, 0.29499999999999998, 0.29999999999999999, 
0.30499999999999999, 0.31, 0.315, 0.32000000000000001, 0.32500000000000001, 
0.33000000000000002, 0.33500000000000002, 0.34000000000000002, 
0.34500000000000003, 0.35000000000000003, 0.35499999999999998, 
0.35999999999999999, 0.36499999999999999, 0.37, 0.375, 0.38, 
0.38500000000000001, 0.39000000000000001, 0.39500000000000002, 
0.40000000000000002, 0.40500000000000003, 0.41000000000000003, 
0.41500000000000004, 0.41999999999999998, 0.42499999999999999, 
0.42999999999999999, 0.435, 0.44, 0.44500000000000001, 0.45000000000000001, 
0.45500000000000002, 0.46000000000000002, 0.46500000000000002, 
0.47000000000000003, 0.47500000000000003, 0.47999999999999998, 
0.48499999999999999, 0.48999999999999999, 0.495, 0.5, 0.505, 
0.51000000000000001, 0.51500000000000001, 0.52000000000000002, 
0.52500000000000002, 0.53000000000000003, 0.53500000000000003, 
0.54000000000000004, 0.54500000000000004, 0.55000000000000004, 
0.55500000000000005, 0.56000000000000005, 0.56500000000000006, 
0.57000000000000006, 0.57500000000000007, 0.57999999999999996, 
0.58499999999999996, 0.58999999999999997, 0.59499999999999997, 
0.59999999999999998, 0.60499999999999998, 0.60999999999999999, 
0.61499999999999999, 0.62, 0.625, 0.63, 0.63500000000000001, 
0.64000000000000001, 0.64500000000000002, 0.65000000000000002, 
0.65500000000000003, 0.66000000000000003, 0.66500000000000004, 
0.67000000000000004, 0.67500000000000004, 0.68000000000000005, 
0.68500000000000005, 0.69000000000000006, 0.69500000000000006, 
0.70000000000000007, 0.70499999999999996, 0.70999999999999996, 
0.71499999999999997, 0.71999999999999997, 0.72499999999999998, 
0.72999999999999998, 0.73499999999999999, 0.73999999999999999, 
0.745, 0.75, 0.755, 0.76000000000000001, 0.76500000000000001, 
0.77000000000000002, 0.77500000000000002, 0.78000000000000003, 
0.78500000000000003, 0.79000000000000004, 0.79500000000000004, 
0.80000000000000004, 0.80500000000000005, 0.81000000000000005, 
0.81500000000000006, 0.82000000000000006, 0.82500000000000007, 
0.83000000000000007, 0.83499999999999996, 0.83999999999999997, 
0.84499999999999997, 0.84999999999999998, 0.85499999999999998, 
0.85999999999999999, 0.86499999999999999, 0.87, 0.875, 0.88, 
0.88500000000000001, 0.89000000000000001, 0.89500000000000002, 
0.90000000000000002, 0.90500000000000003, 0.91000000000000003, 
0.91500000000000004, 0.92000000000000004, 0.92500000000000004, 
0.93000000000000005, 0.93500000000000005, 0.94000000000000006, 
0.94500000000000006, 0.95000000000000007, 0.95500000000000007, 
0.95999999999999996, 0.96499999999999997, 0.96999999999999997, 
0.97499999999999998, 0.97999999999999998, 0.98499999999999999, 
0.98999999999999999, 0.995, 1)
calibration_risk_grid <-
c(0.0050000000000000001, 0.01, 0.014999999999999999, 0.02, 0.025000000000000001, 
0.030000000000000002, 0.034999999999999996, 0.040000000000000001, 
0.044999999999999998, 0.049999999999999996, 0.055, 0.059999999999999998, 
0.065000000000000002, 0.070000000000000007, 0.075000000000000011, 
0.080000000000000002, 0.085000000000000006, 0.090000000000000011, 
0.095000000000000001, 0.10000000000000001, 0.10500000000000001, 
0.11, 0.115, 0.12000000000000001, 0.125, 0.13, 0.13500000000000001, 
0.14000000000000001, 0.14500000000000002, 0.14999999999999999, 
0.155, 0.16, 0.16500000000000001, 0.17000000000000001, 0.17500000000000002, 
0.18000000000000002, 0.185, 0.19, 0.19500000000000001, 0.20000000000000001, 
0.20500000000000002, 0.21000000000000002, 0.215, 0.22, 0.22500000000000001, 
0.23000000000000001, 0.23500000000000001, 0.24000000000000002, 
0.245, 0.25, 0.255, 0.26000000000000001, 0.26500000000000001, 
0.27000000000000002, 0.27500000000000002, 0.28000000000000003, 
0.28500000000000003, 0.29000000000000004, 0.29499999999999998, 
0.29999999999999999, 0.30499999999999999, 0.31, 0.315, 0.32000000000000001, 
0.32500000000000001, 0.33000000000000002, 0.33500000000000002, 
0.34000000000000002, 0.34500000000000003, 0.35000000000000003, 
0.35500000000000004, 0.35999999999999999, 0.36499999999999999, 
0.37, 0.375, 0.38, 0.38500000000000001, 0.39000000000000001, 
0.39500000000000002, 0.40000000000000002, 0.40500000000000003, 
0.41000000000000003, 0.41500000000000004, 0.42000000000000004, 
0.42499999999999999, 0.42999999999999999, 0.435, 0.44, 0.44500000000000001, 
0.45000000000000001, 0.45500000000000002, 0.46000000000000002, 
0.46500000000000002, 0.47000000000000003, 0.47500000000000003, 
0.48000000000000004, 0.48499999999999999, 0.48999999999999999, 
0.495, 0.5)
calibration_spline_df <-
3L
safe_numeric <-
function(x) {
  if (is.numeric(x)) return(as.numeric(x))
  x_chr <- trimws(as.character(x))
  x_chr[x_chr %in% c("", "NA", "NaN", "NULL", "null", "Inf", "-Inf")] <- NA_character_
  suppressWarnings(as.numeric(x_chr))
}
numeric_missing <-
function(x) {
  z <- safe_numeric(x)
  is.na(z) | !is.finite(z)
}
clip_prob <-
function(p, eps = 1e-6) {
  p <- as.numeric(p)
  p[p < eps] <- eps
  p[p > 1 - eps] <- 1 - eps
  p
}
check_required_columns <-
function(df, required_cols, dataset_name) {
  missing_cols <- setdiff(required_cols, names(df))
  if (length(missing_cols) > 0L) {
    stop(
      dataset_name,
      " is missing required columns: ",
      paste(missing_cols, collapse = ", ")
    )
  }
}
make_stratified_foldid <-
function(y, k = 10L, seed = 2026L) {
  y <- as.integer(y)
  if (any(is.na(y)) || !all(y %in% c(0L, 1L))) {
    stop("Outcome must be fully observed and coded 0/1.")
  }
  k_use <- min(as.integer(k), sum(y == 1L), sum(y == 0L))
  if (k_use < 3L) stop("At least three valid folds are required.")

  set.seed(seed)
  foldid <- integer(length(y))
  for (cls in c(0L, 1L)) {
    idx <- which(y == cls)
    foldid[idx] <- sample(rep(seq_len(k_use), length.out = length(idx)))
  }
  foldid
}
make_grouped_stratified_foldid <-
function(y, group, k = 10L, seed = 2026L) {
  y <- as.integer(y)
  group <- as.character(group)
  group_df <- data.frame(group = group, y = y, stringsAsFactors = FALSE) %>%
    group_by(group) %>%
    summarise(y = first(y), .groups = "drop")

  group_fold <- make_stratified_foldid(group_df$y, k = k, seed = seed)
  fold_map <- setNames(group_fold, group_df$group)
  as.integer(fold_map[group])
}
quantile_safe <-
function(x, p) {
  if (all(is.na(x))) return(NA_real_)
  as.numeric(stats::quantile(x, probs = p, na.rm = TRUE, names = FALSE, type = 6))
}
prepare_mice_data <-
function(df, variables, outcome, dataset_name) {
  required <- unique(c(outcome, variables))
  check_required_columns(df, required, dataset_name)
  out <- df[, required, drop = FALSE]

  for (v in variables) {
    z <- safe_numeric(out[[v]])
    z[!is.finite(z)] <- NA_real_
    if (v %in% binary_predictors) {
      invalid <- sort(unique(z[!is.na(z) & !(z %in% c(0, 1))]))
      if (length(invalid) > 0L) {
        stop(dataset_name, " has invalid binary values in ", v)
      }
      out[[v]] <- factor(z, levels = c(0, 1))
    } else {
      out[[v]] <- z
    }
  }

  y <- safe_numeric(out[[outcome]])
  if (any(is.na(y)) || !all(y %in% c(0, 1))) {
    stop(dataset_name, " outcome must be complete and coded 0/1.")
  }
  out[[outcome]] <- factor(y, levels = c(0, 1))
  out
}
build_mice_specification <-
function(
    mice_data,
    outcome,
    include_outcome_as_predictor,
    continuous_method = "pmm",
    binary_method = "logreg"
) {
  ini <- mice::mice(mice_data, maxit = 0, printFlag = FALSE)
  method <- ini$method
  predictor_matrix <- ini$predictorMatrix
  method[] <- ""

  for (v in names(mice_data)) {
    if (v == outcome || !any(is.na(mice_data[[v]]))) next
    if (is.factor(mice_data[[v]]) && nlevels(mice_data[[v]]) == 2L) {
      method[v] <- binary_method
    } else {
      method[v] <- continuous_method
    }
  }

  predictor_matrix[,] <- 1
  diag(predictor_matrix) <- 0
  method[outcome] <- ""
  predictor_matrix[outcome, ] <- 0

  if (isTRUE(include_outcome_as_predictor)) {
    predictor_matrix[, outcome] <- 1
    predictor_matrix[outcome, outcome] <- 0
  } else {
    predictor_matrix[, outcome] <- 0
  }

  list(method = method, predictor_matrix = predictor_matrix)
}
complete_mice_as_numeric <-
function(mids_object, imputation_number, outcome) {
  d <- mice::complete(mids_object, action = imputation_number)
  for (v in names(d)) {
    if (is.factor(d[[v]])) {
      d[[v]] <- suppressWarnings(as.numeric(as.character(d[[v]])))
    } else {
      d[[v]] <- safe_numeric(d[[v]])
    }
  }
  d[[outcome]] <- as.integer(d[[outcome]])
  d
}
check_mi_completed <-
function(mice_data, mids_object, completed, variables,
                               outcome, include_outcome_as_predictor, context) {
  pm <- mids_object$predictorMatrix
  if (!outcome %in% colnames(pm) || !outcome %in% rownames(pm))
    stop(context, ": actual MICE matrix lacks the outcome row/column")
  if (any(pm[outcome, ] != 0) || mids_object$method[[outcome]] != "")
    stop(context, ": outcome was targeted for imputation")
  if (!isTRUE(include_outcome_as_predictor) && any(pm[, outcome] != 0))
    stop(context, ": outcome present in actual MICE predictor matrix")
  for (d in completed) {
    if (nrow(d) != nrow(mice_data) || !identical(names(d), names(mice_data)))
      stop(context, ": imputed data dimensions/order changed")
    for (v in c(outcome, variables)) {
      z <- safe_numeric(mice_data[[v]])
      observed <- !is.na(z)
      w <- safe_numeric(d[[v]])
      if (any(!is.finite(w)) || !identical(unname(w[observed]), unname(z[observed])))
        stop(context, ": observed values changed or nonfinite completion: ", v)
      if (v %in% c(outcome, binary_predictors) && any(!w %in% c(0,1)))
        stop(context, ": nonbinary imputed indicator: ", v)
    }
  }
  invisible(TRUE)
}
run_mice_imputation <-
function(
    df,
    variables,
    outcome,
    dataset_name,
    m = 10L,
    maxit = 10L,
    seed = 2026L,
    donors = 5L,
    include_outcome_as_predictor = FALSE,
    print_flag = FALSE
) {
  mice_data <- prepare_mice_data(df, variables, outcome, dataset_name)
  spec <- build_mice_specification(
    mice_data,
    outcome,
    include_outcome_as_predictor,
    continuous_method = mice_continuous_method,
    binary_method = mice_binary_method
  )

  mids_object <- mice::mice(
    data = mice_data,
    m = m,
    maxit = maxit,
    method = spec$method,
    predictorMatrix = spec$predictor_matrix,
    seed = seed,
    donors = donors,
    printFlag = print_flag,
    remove.constant = TRUE,
    remove.collinear = TRUE,
    ridge = 1e-05
  )

  completed <- lapply(seq_len(m), function(i) {
    complete_mice_as_numeric(mids_object, i, outcome)
  })
  names(completed) <- paste0("imp", seq_len(m))

  remaining <- vapply(completed, function(d) {
    any(vapply(d[, variables, drop = FALSE], function(x) any(is.na(x)), logical(1)))
  }, logical(1))

  if (any(remaining)) {
    stop(dataset_name, " retains missing predictor values after MICE.")
  }

  # Additive QC: inspect the ACTUAL mids specification and verify observed
  # predictors/outcome were not changed. These checks consume no random draws.
  check_mi_completed(mice_data, mids_object, completed, variables, outcome,
                     include_outcome_as_predictor, dataset_name)

  list(
    mids = mids_object,
    completed = completed,
    method = spec$method,
    predictor_matrix = spec$predictor_matrix,
    include_outcome_as_predictor = include_outcome_as_predictor,
    logged_events = mids_object$loggedEvents
  )
}
run_model_specific_mice <-
function(
    df,
    specs,
    outcome,
    dataset_name,
    seed,
    include_outcome_as_predictor,
    print_flag = FALSE
) {
  out <- lapply(seq_along(specs), function(i) {
    model_name <- names(specs)[i]
    run_mice_imputation(
      df = df,
      variables = specs[[model_name]],
      outcome = outcome,
      dataset_name = paste(dataset_name, model_name),
      m = mice_m,
      maxit = mice_maxit,
      seed = seed + i,
      donors = mice_donors,
      include_outcome_as_predictor = include_outcome_as_predictor,
      print_flag = print_flag
    )
  })
  names(out) <- names(specs)
  out
}
make_numeric_matrix <-
function(df, predictors, context = "data") {
  check_required_columns(df, predictors, context)
  x <- as.matrix(df[, predictors, drop = FALSE])
  storage.mode(x) <- "double"
  if (any(!is.finite(x))) {
    stop(context, " contains missing/non-finite predictor values.")
  }
  x
}
standardize_from_training <-
function(x) {
  center <- colMeans(x)
  scale <- apply(x, 2, stats::sd)
  scale[!is.finite(scale) | scale == 0] <- 1
  x_std <- sweep(sweep(x, 2, center, "-"), 2, scale, "/")
  list(x = x_std, center = center, scale = scale)
}
apply_standardization <-
function(x, center, scale) {
  missing_features <- setdiff(names(center), colnames(x))
  if (length(missing_features) > 0L) {
    stop("Prediction matrix is missing features: ", paste(missing_features, collapse = ", "))
  }
  x <- x[, names(center), drop = FALSE]
  sweep(sweep(x, 2, center, "-"), 2, scale, "/")
}
fit_ridge_complete <-
function(
    train_df,
    predictors,
    outcome,
    foldid,
    lambda_choice = "lambda.min"
) {
  y <- as.integer(safe_numeric(train_df[[outcome]]))
  if (any(is.na(y)) || !all(y %in% c(0L, 1L))) {
    stop("Training outcome must be complete and coded 0/1.")
  }

  x_raw <- make_numeric_matrix(train_df, predictors, "training data")
  pp <- standardize_from_training(x_raw)

  cvfit <- glmnet::cv.glmnet(
    x = pp$x,
    y = y,
    family = "binomial",
    alpha = 0,
    foldid = foldid,
    type.measure = "deviance",
    standardize = FALSE,
    intercept = TRUE,
    keep = FALSE  # saved cross-validation predictions are not used
  )

  selected_lambda <- if (lambda_choice == "lambda.min") {
    cvfit$lambda.min
  } else if (lambda_choice == "lambda.1se") {
    cvfit$lambda.1se
  } else {
    stop("lambda_choice must be lambda.min or lambda.1se.")
  }

  list(
    cvfit = cvfit,
    predictors = predictors,
    outcome = outcome,
    center = pp$center,
    scale = pp$scale,
    selected_lambda = selected_lambda,
    lambda_choice = lambda_choice,
    training_n = length(y),
    training_events = sum(y == 1L)
  )
}
predict_ridge_complete <-
function(fit, new_df) {
  x_raw <- make_numeric_matrix(new_df, fit$predictors, "prediction data")
  x_std <- apply_standardization(x_raw, fit$center, fit$scale)
  pred <- predict(
    fit$cvfit,
    newx = x_std,
    s = fit$selected_lambda,
    type = "response"
  )
  clip_prob(as.numeric(pred))
}
fit_mi_model_set <-
function(
    imputed_data_list,
    predictors,
    outcome,
    foldid,
    lambda_choice = "lambda.min"
) {
  fits <- lapply(imputed_data_list, function(d) {
    fit_ridge_complete(
      train_df = d,
      predictors = predictors,
      outcome = outcome,
      foldid = foldid,
      lambda_choice = lambda_choice
    )
  })

  list(
    fits = fits,
    predictors = predictors,
    outcome = outcome,
    m = length(fits),
    lambda_choice = lambda_choice
  )
}
fit_all_mi_models <-
function(
    imputed_data_by_model,
    specs,
    outcome,
    foldid,
    lambda_choice = "lambda.min"
) {
  out <- lapply(names(specs), function(model_name) {
    fit_mi_model_set(
      imputed_data_list = imputed_data_by_model[[model_name]],
      predictors = specs[[model_name]],
      outcome = outcome,
      foldid = foldid,
      lambda_choice = lambda_choice
    )
  })
  names(out) <- names(specs)
  out
}
predict_mi_model_set <-
function(model_set, completed_new_list) {
  if (length(completed_new_list) == 0L) stop("No completed prediction datasets supplied.")

  prediction_matrix <- do.call(cbind, lapply(model_set$fits, function(fit) {
    do.call(cbind, lapply(completed_new_list, function(d) {
      predict_ridge_complete(fit, d)
    }))
  }))

  clip_prob(rowMeans(prediction_matrix))
}
extract_mi_preprocessing_audit <-
function(model_sets) {
  bind_rows(lapply(names(model_sets), function(model_name) {
    bind_rows(lapply(seq_along(model_sets[[model_name]]$fits), function(i) {
      fit <- model_sets[[model_name]]$fits[[i]]
      data.frame(
        model = model_name,
        model_label = unname(model_labels[model_name]),
        development_imputation = i,
        feature = names(fit$center),
        center = as.numeric(fit$center),
        scale = as.numeric(fit$scale),
        lambda = fit$selected_lambda,
        standardization_source = "MIMIC-IV development imputation",
        external_reestimation = FALSE,
        stringsAsFactors = FALSE
      )
    }))
  }))
}
extract_mi_coefficients <-
function(model_sets) {
  bind_rows(lapply(names(model_sets), function(model_name) {
    bind_rows(lapply(seq_along(model_sets[[model_name]]$fits), function(i) {
      fit <- model_sets[[model_name]]$fits[[i]]
      coef_mat <- as.matrix(coef(fit$cvfit, s = fit$selected_lambda))
      data.frame(
        model = model_name,
        development_imputation = i,
        feature = rownames(coef_mat),
        coefficient_on_standardized_scale = as.numeric(coef_mat[, 1]),
        lambda = fit$selected_lambda,
        stringsAsFactors = FALSE
      )
    }))
  }))
}
calc_metrics <-
function(y_true, pred_prob) {
  y_true <- as.integer(y_true)
  pred_prob <- clip_prob(pred_prob)
  keep <- !is.na(y_true) & !is.na(pred_prob)
  y_true <- y_true[keep]
  pred_prob <- pred_prob[keep]

  prevalence <- mean(y_true == 1L)
  brier <- mean((pred_prob - y_true)^2)
  null_brier <- prevalence * (1 - prevalence)

  if (length(unique(y_true)) < 2L) {
    return(c(
      AUC = NA_real_,
      AUPRC = NA_real_,
      Brier = brier,
      Scaled_Brier = ifelse(null_brier > 0, 1 - brier / null_brier, NA_real_),
      Calibration_intercept = NA_real_,
      Calibration_slope = NA_real_,
      Observed_event_rate = prevalence,
      Mean_predicted_risk = mean(pred_prob),
      O_E_ratio = ifelse(sum(pred_prob) > 0, sum(y_true) / sum(pred_prob), NA_real_)
    ))
  }

  roc_obj <- pROC::roc(y_true, pred_prob, quiet = TRUE, direction = "<")
  auc_value <- as.numeric(pROC::auc(roc_obj))

  pr_obj <- PRROC::pr.curve(
    scores.class0 = pred_prob[y_true == 1L],
    scores.class1 = pred_prob[y_true == 0L],
    curve = FALSE
  )

  logit_pred <- qlogis(pred_prob)

  cal_intercept <- tryCatch({
    fit_i <- glm(y_true ~ offset(logit_pred), family = binomial())
    as.numeric(coef(fit_i)[1])
  }, error = function(e) NA_real_)

  cal_slope <- tryCatch({
    fit_s <- glm(y_true ~ logit_pred, family = binomial())
    as.numeric(coef(fit_s)[2])
  }, error = function(e) NA_real_)

  c(
    AUC = auc_value,
    AUPRC = pr_obj$auc.integral,
    Brier = brier,
    Scaled_Brier = ifelse(null_brier > 0, 1 - brier / null_brier, NA_real_),
    Calibration_intercept = cal_intercept,
    Calibration_slope = cal_slope,
    Observed_event_rate = prevalence,
    Mean_predicted_risk = mean(pred_prob),
    O_E_ratio = ifelse(sum(pred_prob) > 0, sum(y_true) / sum(pred_prob), NA_real_)
  )
}
calc_incremental_metrics <-
function(metric_matrix) {
  c(
    Delta_AUC = metric_matrix["M24_L24", "AUC"] - metric_matrix["M12_L24", "AUC"],
    Delta_AUPRC = metric_matrix["M24_L24", "AUPRC"] - metric_matrix["M12_L24", "AUPRC"],
    Brier_reduction = metric_matrix["M12_L24", "Brier"] - metric_matrix["M24_L24", "Brier"],
    Delta_Scaled_Brier = metric_matrix["M24_L24", "Scaled_Brier"] - metric_matrix["M12_L24", "Scaled_Brier"]
  )
}
roc_curve_on_grid <-
function(y, pred, fpr_grid = roc_fpr_grid) {
  roc_obj <- pROC::roc(y, clip_prob(pred), quiet = TRUE, direction = "<")
  fpr <- 1 - roc_obj$specificities
  tpr <- roc_obj$sensitivities

  ord <- order(fpr, tpr)
  fpr <- fpr[ord]
  tpr <- tpr[ord]

  tmp <- data.frame(fpr = fpr, tpr = tpr) %>%
    group_by(fpr) %>%
    summarise(tpr = max(tpr), .groups = "drop") %>%
    arrange(fpr)

  if (tmp$fpr[1] > 0) tmp <- bind_rows(data.frame(fpr = 0, tpr = 0), tmp)
  if (tail(tmp$fpr, 1) < 1) tmp <- bind_rows(tmp, data.frame(fpr = 1, tpr = 1))

  out <- approx(
    x = tmp$fpr,
    y = tmp$tpr,
    xout = fpr_grid,
    method = "linear",
    ties = max,
    rule = 2
  )$y

  out <- pmin(1, pmax(0, out))
  cummax(out)
}
fit_calibration_curve <-
function(
    y,
    pred,
    risk_grid = calibration_risk_grid,
    spline_df = calibration_spline_df
) {
  y <- as.integer(y)
  pred <- clip_prob(pred)
  lp <- qlogis(pred)
  new_lp <- qlogis(clip_prob(risk_grid))

  fit <- tryCatch(
    glm(
      y ~ splines::ns(lp, df = spline_df),
      family = binomial()
    ),
    error = function(e) NULL
  )

  if (is.null(fit)) {
    fit <- tryCatch(glm(y ~ lp, family = binomial()), error = function(e) NULL)
  }

  if (is.null(fit)) return(rep(NA_real_, length(risk_grid)))

  out <- tryCatch(
    predict(fit, newdata = data.frame(lp = new_lp), type = "response"),
    error = function(e) rep(NA_real_, length(risk_grid))
  )

  pmin(1, pmax(0, as.numeric(out)))
}
metrics_from_prediction_list <-
function(y, prediction_list) {
  mat <- do.call(rbind, lapply(prediction_list, function(p) calc_metrics(y, p)))
  rownames(mat) <- names(prediction_list)
  mat
}
curves_from_prediction_list <-
function(y, prediction_list) {
  list(
    roc = lapply(prediction_list, function(p) roc_curve_on_grid(y, p)),
    calibration = lapply(prediction_list, function(p) fit_calibration_curve(y, p))
  )
}
recover_checkpoint <-
function(path) {
  bak <- paste0(path, ".bak")
  if (!file.exists(path) && file.exists(bak)) {
    if (!file.rename(bak, path)) stop("Cannot recover checkpoint: ", path)
  }
  if (file.exists(path) && file.exists(bak)) {
    test <- tryCatch({readRDS(path); TRUE}, error=function(e) FALSE)
    if (!test) {
      if (unlink(path) != 0L || !file.rename(bak, path)) stop("Cannot restore checkpoint: ", path)
    } else unlink(bak)
  }
}
save_checkpoint <-
function(x, path) {
  recover_checkpoint(path)
  tmp <- paste0(path, ".tmp")
  bak <- paste0(path, ".bak")
  saveRDS(x, tmp)
  # Validate the serialized file before rotating the last valid version.
  invisible(readRDS(tmp))
  if (file.exists(path) && !file.rename(path, bak)) stop("Cannot rotate checkpoint: ", path)
  if (!file.rename(tmp, path)) {
    if (file.exists(bak)) file.rename(bak, path)
    stop("Cannot commit checkpoint: ", path)
  }
  if (file.exists(bak)) unlink(bak)
  invisible(TRUE)
}
run_checkpointed_batches <-
function(
    indices,
    worker_fun,
    checkpoint_file,
    batch_size,
    use_parallel = TRUE,
    label = "bootstrap"
) {
  recover_checkpoint(checkpoint_file)
  if (file.exists(checkpoint_file)) {
    results <- readRDS(checkpoint_file)
    if (is.null(names(results))) names(results) <- character(length(results))
  } else {
    results <- list()
  }

  # A previously FAILED draw is not complete: retry it on the next run.
  successful_names <- names(results)[vapply(results, function(x) isTRUE(x$ok), logical(1))]
  completed_ids <- suppressWarnings(as.integer(successful_names))
  completed_ids <- completed_ids[is.finite(completed_ids)]
  remaining <- setdiff(indices, completed_ids)

  if (length(remaining) == 0L) {
    cat(label, ": all iterations already available from checkpoint.\n")
    return(results[as.character(indices)])
  }

  batches <- split(remaining, ceiling(seq_along(remaining) / batch_size))

  for (b in seq_along(batches)) {
    ids <- batches[[b]]
    cat(
      label,
      ": running batch ",
      b,
      "/",
      length(batches),
      " (iterations ",
      min(ids),
      "-",
      max(ids),
      ")\n",
      sep = ""
    )

    if (use_parallel) {
      batch_res <- future.apply::future_lapply(
        ids,
        worker_fun,
        future.seed = TRUE,
        future.packages = c("mice", "glmnet", "pROC", "PRROC", "dplyr", "tidyr")
      )
    } else {
      batch_res <- lapply(ids, worker_fun)
    }

    names(batch_res) <- as.character(ids)
    results[names(batch_res)] <- batch_res
    save_checkpoint(results, checkpoint_file)
  }

  results[as.character(indices)]
}
mode01 <-
function(x) {
  z <- safe_numeric(x)
  z <- z[!is.na(z)]
  if (length(z) == 0L) return(0)
  tab <- table(z)
  as.numeric(names(tab)[which.max(tab)])
}
build_deterministic_preprocessor <-
function(
    development_df,
    predictors,
    indicator_vars = NULL
) {
  if (is.null(indicator_vars)) {
    indicator_vars <- predictors[vapply(
      predictors,
      function(v) any(numeric_missing(development_df[[v]])),
      logical(1)
    )]
  }

  fill_values <- vapply(predictors, function(v) {
    z <- safe_numeric(development_df[[v]])
    if (v %in% binary_predictors) {
      mode01(z)
    } else {
      stats::median(z, na.rm = TRUE)
    }
  }, numeric(1))

  if (any(!is.finite(fill_values))) {
    stop("Non-finite deterministic imputation values.")
  }

  list(
    predictors = predictors,
    indicator_vars = indicator_vars,
    fill_values = fill_values
  )
}
apply_deterministic_preprocessor <-
function(df, preprocessor) {
  x_df <- data.frame(row_id = seq_len(nrow(df)))
  x_df$row_id <- NULL

  for (v in preprocessor$predictors) {
    z <- safe_numeric(df[[v]])
    miss <- is.na(z) | !is.finite(z)
    z[miss] <- preprocessor$fill_values[v]
    x_df[[v]] <- z
    if (v %in% preprocessor$indicator_vars) {
      x_df[[paste0(v, "__missing")]] <- as.integer(miss)
    }
  }
  x_df
}
fit_frozen_deployment_model <-
function(
    development_df,
    predictors,
    outcome,
    foldid,
    indicator_vars = NULL,
    lambda_choice = "lambda.min"
) {
  preprocessor <- build_deterministic_preprocessor(
    development_df,
    predictors,
    indicator_vars = indicator_vars
  )
  transformed <- apply_deterministic_preprocessor(development_df, preprocessor)
  transformed[[outcome]] <- as.integer(development_df[[outcome]])
  features <- setdiff(names(transformed), outcome)

  fit <- fit_ridge_complete(
    train_df = transformed,
    predictors = features,
    outcome = outcome,
    foldid = foldid,
    lambda_choice = lambda_choice
  )

  list(
    preprocessor = preprocessor,
    fit = fit,
    features = features,
    outcome = outcome
  )
}
predict_frozen_deployment_model <-
function(pipeline, new_df) {
  transformed <- apply_deterministic_preprocessor(new_df, pipeline$preprocessor)
  predict_ridge_complete(pipeline$fit, transformed)
}
