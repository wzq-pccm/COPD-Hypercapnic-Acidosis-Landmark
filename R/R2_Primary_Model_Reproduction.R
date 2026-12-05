# ============================================================================
# R2_Primary_Model_Reproduction.R | Public analysis code
# Comparative prognostic performance of later versus earlier clinical information
# in ICU patients with COPD and documented hypercapnic acidosis.
# Original revision: R2_PRIMARY_REPRODUCTION_20261130_v1.
# Source revision SHA-256: 8e789b27facfbe71ef98584732f688cda56d0bdd0e60e7edbdba9ad48428928b
# Run R00 and R0 first, using either historical workbooks or SQL exports.
# R1 is descriptive; R2 requires R0 PASS and the two R0 master RDS files.
# Put the supplied, data-free R2_engine.R in the repository R/ directory.
# Run from the repository root, or set COPD_PROJECT_ROOT explicitly.
# R 4.6.0 and original package versions are recommended; no automatic installs.
# Default final run: MICE m=20/maxit=10, 200 internal and 500 external draws,
# repeated for the separately fitted fixed missing-data sensitivity models.
# COPD_R2_MODE=smoke uses a separate output folder and cannot produce R2 PASS.
# Set COPD_R2_RESTART_CHECKPOINTS=1 only to discard incompatible checkpoints;
# set it back to 0 before an ordinary resume. Do not run two jobs in one folder.
# All results, model objects, MI data, predictions and checkpoints stay private.
# Review disclosure permissions before publishing any aggregate/parameter files.
# Public changes: portable paths, dependency checks, release/engine checkpoint
# provenance, input-integrity check, and corrected Table 2 rounding reference.
# No changes to model specifications, statistical estimators, RNG, or sampling.
# ============================================================================

PROJECT_ROOT <- normalizePath(Sys.getenv("COPD_PROJECT_ROOT", unset = "."),
                              winslash = "/", mustWork = TRUE)
data_dir <- Sys.getenv("COPD_RESULTS_DIR", unset = file.path(PROJECT_ROOT, "results_private"))
r0_dir <- Sys.getenv("COPD_REVISION_R0_DIR", unset = file.path(data_dir, "R0_Data_QC"))
engine_reference <- Sys.getenv("COPD_R2_ENGINE_REFERENCE", unset = file.path(PROJECT_ROOT, "R", "R2_engine.R"))
run_mode <- Sys.getenv("COPD_R2_MODE", unset = "final")
if (!run_mode %in% c("final", "smoke")) stop("COPD_R2_MODE must be final or smoke")
restart_flag <- Sys.getenv("COPD_R2_RESTART_CHECKPOINTS", unset = "0")
if (!restart_flag %in% c("0", "1")) stop("COPD_R2_RESTART_CHECKPOINTS must be 0 or 1")
restart_checkpoints <- identical(restart_flag, "1")
# The final override is the actual output folder, consistent with R0/R1.
# Smoke always has a different output folder, including with an override.
final_override <- Sys.getenv("COPD_REVISION_R2_DIR", unset = "")
final_dir <- if (nzchar(final_override)) final_override else file.path(data_dir, "R2_Primary_Model")
out_dir <- if (run_mode == "final") final_dir else if (nzchar(final_override))
  file.path(dirname(final_dir), paste0(basename(final_dir), "_SMOKE_NOT_FOR_PUBLICATION")) else
  file.path(data_dir, "R2_SMOKE_NOT_FOR_PUBLICATION")
if (identical(normalizePath(out_dir, winslash = "/", mustWork = FALSE),
              normalizePath(r0_dir, winslash = "/", mustWork = FALSE)))
  stop("R2 output must not be the R0 input folder")
dir.create(out_dir,recursive=TRUE,showWarnings=FALSE)
if(!dir.exists(out_dir)) stop("Cannot create R2 output directory")
for(nm in c("R2_PASS.txt","R2_REVIEW.txt","R2_FAILED.txt","R2_COMPLETE.txt","R2_SMOKE_COMPLETE.txt")) {
  f <- file.path(out_dir,nm)
  if(file.exists(f) && unlink(f)!=0L) stop("Cannot clear stale status file: ",f)
}
# No rm(list=ls()): protect the user's RStudio workspace.
r2_main <- function() {
  on.exit(if(requireNamespace("future",quietly=TRUE)) future::plan(future::sequential),add=TRUE)
options(
  stringsAsFactors = FALSE,
  warn = 1,
  future.globals.maxSize = 16 * 1024^3
)

# -----------------------------
# 1. Packages
# -----------------------------
packages <- c(
  "readxl",
  "dplyr",
  "tidyr",
  "ggplot2",
  "pROC",
  "PRROC",
  "glmnet",
  "mice",
  "future",
  "future.apply",
  "openxlsx"
)

missing_packages <- packages[!vapply(packages, requireNamespace, logical(1), quietly = TRUE)]
if (length(missing_packages)) {
  stop("Missing R packages: ", paste(missing_packages, collapse = ", "),
       ". Install the documented versions before running R2; this script never installs or upgrades packages.")
}
# Historical final-run versions from R2_runtime.csv; mismatches are reported,
# not silently repaired. A different platform/version may change numerical results.
reference_packages <- c(readxl="1.4.5", dplyr="1.2.1", tidyr="1.3.2",
  ggplot2="4.0.3", pROC="1.19.0.1", PRROC="1.4", glmnet="4.1.10",
  mice="3.19.0", future="1.70.0", future.apply="1.20.2", openxlsx="4.2.8.1")
actual_packages <- vapply(packages, function(p) as.character(utils::packageVersion(p)), character(1))
version_differences <- names(reference_packages)[actual_packages[names(reference_packages)] != reference_packages]
if (as.character(getRversion()) != "4.6.0" || length(version_differences)) {
  message("Historical environment differs: R=", getRversion(),
          "; differing packages=", paste(version_differences, collapse=", "),
          ". Check the runtime record and manuscript reproduction QC.")
}

# Validate the data-free historical engine before expensive computation.
# Canonicalize line endings for the archived Windows MD5 used by R4-R7.
# This permits ordinary Git checkout LF/CRLF conversion, not code changes.
if (!file.exists(engine_reference)) stop("Missing reference R2_engine.R: ", engine_reference)
engine_reference_lines <- readLines(engine_reference, warn = FALSE, encoding = "UTF-8")
engine_reference_tmp <- tempfile(fileext = ".R")
on.exit(unlink(engine_reference_tmp), add = TRUE)
writeBin(charToRaw(paste0(paste(engine_reference_lines, collapse = "\r\n"), "\r\n")), engine_reference_tmp)
engine_reference_md5 <- unname(as.character(tools::md5sum(engine_reference_tmp)))
if (!identical(engine_reference_md5, "d3922a3a42557c75113b15395ce89b88"))
  stop("Reference engine does not match the archived formal R2 engine. Use the supplied, unedited R2_engine.R.")
reference_engine_expr <- parse(file = engine_reference_tmp, keep.source = FALSE)

suppressPackageStartupMessages({
  library(readxl)
  library(dplyr)
  library(tidyr)
  library(ggplot2)
  library(pROC)
  library(PRROC)
  library(glmnet)
  library(mice)
  library(future)
  library(future.apply)
})

# -----------------------------
# 2. Paths and locked formal settings
# -----------------------------
# Formal by default. Optional smoke mode has a separate directory and cannot pass.
analysis_mode <- run_mode
base_dir <- data_dir
mimic_file <- file.path(r0_dir, "MIMIC_master.rds")
eicu_file <- file.path(r0_dir, "EICU_master.rds")
reset_checkpoints <- restart_checkpoints
output_dir <- out_dir
tables_dir         <- file.path(output_dir, "Tables")
plot_data_dir      <- file.path(output_dir, "PlotData")
models_dir         <- file.path(output_dir, "Models")
audit_dir          <- file.path(output_dir, "Audit")
checkpoint_dir     <- file.path(output_dir, "Checkpoints")
supplementary_dir  <- file.path(output_dir, "Supplementary")

if (isTRUE(reset_checkpoints) && dir.exists(checkpoint_dir)) {
  unlink(checkpoint_dir, recursive = TRUE, force = TRUE)
}

for (d in c(output_dir, tables_dir, plot_data_dir, models_dir,
            audit_dir, checkpoint_dir, supplementary_dir)) {
  if (!dir.exists(d)) dir.create(d, recursive = TRUE)
}

# Formal manuscript parameters; smoke overrides are isolated below.
mice_m <- 20L
mice_maxit <- 10L
n_boot_internal <- 200L
n_boot_external <- 500L
n_boot_deployment_internal <- 200L
n_boot_deployment_external <- 500L
batch_size_internal <- 10L
batch_size_external <- 5L
nfolds_final <- 10L
nfolds_bootstrap <- 10L
manuscript_prefix <- if (analysis_mode == "final") "MANUSCRIPT" else "SMOKE_NOT_FOR_PUBLICATION"
if (analysis_mode == "smoke") {
  mice_m <- 2L; mice_maxit <- 2L
  n_boot_internal <- n_boot_external <- 3L
  n_boot_deployment_internal <- n_boot_deployment_external <- 3L
  batch_size_internal <- batch_size_external <- 1L
}

mice_donors <- 5L
mice_continuous_method <- "pmm"
mice_binary_method <- "logreg"

# Original submitted primary method (unchanged):
# Outcome-assisted imputation of evaluation predictors can leak the target.
# Exclude death_28d_after_landmark from MICE predictors for BOTH datasets,
# including MIMIC bootstrap samples. It remains an outcome for fitting.
mice_include_outcome_in_mimic <- FALSE
mice_include_outcome_in_eicu <- FALSE
if (isTRUE(mice_include_outcome_in_mimic) || isTRUE(mice_include_outcome_in_eicu)) {
  stop("Outcome must not be used as a predictor in MICE in either cohort.")
}

lambda_choice <- "lambda.min"  # original locked choice; or "lambda.1se"
primary_landmark <- 24L
outcome_var <- "death_28d_after_landmark"
seed_main <- 20260724L
script_version <- "R2_PRIMARY_REPRODUCTION_20261130_v1"
public_release_revision <- "public_v1"

# Strict guards for these locked extracted datasets.
expected_mimic_n <- 1009L
expected_mimic_events <- 201L
expected_eicu_n <- 2112L
expected_eicu_events <- 249L

# Limit Windows to 2 workers to reduce simultaneous MICE RAM use.
available_cores <- parallel::detectCores(logical = FALSE)
if (length(available_cores) != 1L || !is.finite(available_cores) || available_cores < 1L) {
  available_cores <- 1L
}
parallel_workers <- min(2L, max(1L, available_cores - 1L))
if (nzchar(Sys.getenv("COPD_R2_WORKERS"))) {
  requested_workers <- suppressWarnings(as.integer(Sys.getenv("COPD_R2_WORKERS")))
  if (is.na(requested_workers) || !requested_workers %in% c(1L, 2L)) stop("COPD_R2_WORKERS must be 1 or 2")
  parallel_workers <- requested_workers
}
use_parallel <- parallel_workers > 1L

if (use_parallel) {
  future::plan(future::multisession, workers = parallel_workers)
} else {
  future::plan(future::sequential)
}

RNGkind("L'Ecuyer-CMRG", normal.kind = "Inversion", sample.kind = "Rejection")
set.seed(seed_main)

# Curve grids used for saving redrawable figure data.
roc_fpr_grid <- seq(0, 1, by = 0.005)
calibration_risk_grid <- seq(0.005, 0.50, by = 0.005)
calibration_spline_df <- 3L

cat("\n========== L24 ANALYSIS MODE: ", toupper(analysis_mode), " ==========\n", sep = "")
cat("Input: ", base_dir, "\nOutput: ", output_dir, "\n", sep = "")
cat("MICE m/maxit: ", mice_m, "/", mice_maxit,
    "; CV folds: ", nfolds_final,
    "; primary internal/external B: ", n_boot_internal, "/", n_boot_external,
    "; parallel workers: ", parallel_workers, "\n", sep = "")
cat("Observed outcome enters MICE predictors: FALSE (both datasets)\n")
cat("=================================================\n\n")
writeLines(c(
  paste("ANALYSIS MODE:", toupper(analysis_mode)),
  if (analysis_mode == "final") "FINAL MANUSCRIPT ANALYSIS" else "SMOKE TEST ONLY - DO NOT REPORT",
  paste("MIMIC expected:", expected_mimic_n, "rows /", expected_mimic_events, "events"),
  paste("eICU expected:", expected_eicu_n, "rows /", expected_eicu_events, "events"),
  "R0-locked source cohort; the source SQL enforced strict MIMIC arterial specimens.",
  "Predictor MICE excludes the observed death outcome in both cohorts.",
  paste("Primary bootstrap iterations:", n_boot_internal, "internal;", n_boot_external, "external"),
  paste("Deployment bootstrap iterations:", n_boot_deployment_internal, "internal;", n_boot_deployment_external, "external")
), file.path(output_dir, "READ_ME_RUN_MODE.txt"))

# -----------------------------
# 3. Locked predictor definitions
# -----------------------------
model_specs <- list(
  M12_L24 = c(
    "age",
    "female",
    "m12_ph",
    "m12_pco2",
    "m12_hr_median_6_12h",
    "m12_rr_last_by_12h",
    "m12_spo2_median_6_12h",
    "m12_gcs_last_by_12h",
    "m12_bun_last_by_12h",
    "imv_status_12h"
  ),
  M24_L24 = c(
    "age",
    "female",
    "m24_ph",
    "m24_pco2",
    "m24_hr_median_12_24h",
    "m24_rr_last_by_24h",
    "m24_spo2_median_12_24h",
    "m24_gcs_last_by_24h",
    "m24_bun_last_by_24h",
    "imv_status_24h"
  )
)

model_labels <- c(
  M12_L24 = "M12-L24 earlier-information model",
  M24_L24 = "M24-L24 later-information model"
)

binary_predictors <- c(
  "female",
  "imv_status_12h",
  "imv_status_24h"
)

support_vars <- c(
  "niv_any_0_6h",
  "vasopressor_any_0_6h"
)

measurement_process_vars <- c(
  "paired_bg_n_by_12h",
  "paired_bg_n_by_24h",
  "new_paired_bg_n_12_24h",
  "new_paired_bg_available_12_24h",
  "hours_since_latest_paired_bg_at_12h",
  "hours_since_latest_paired_bg_at_24h",
  "any_post_icu_paired_bg_by_12h",
  "any_post_icu_paired_bg_by_24h",
  "m12_bg_same_as_eligibility_bg",
  "m24_bg_same_as_eligibility_bg",
  "m24_bg_carried_forward_from_12h",
  "ph_change_12_to_24h",
  "pco2_change_12_to_24h"
)

all_predictors <- unique(unlist(model_specs, use.names = FALSE))
all_binary_vars <- unique(c(
  outcome_var,
  binary_predictors,
  support_vars,
  "new_paired_bg_available_12_24h",
  "death_7d_after_landmark",
  "any_post_icu_paired_bg_by_12h",
  "any_post_icu_paired_bg_by_24h",
  "m12_bg_same_as_eligibility_bg",
  "m24_bg_same_as_eligibility_bg",
  "m24_bg_carried_forward_from_12h",
  "death_28d_after_landmark",
  "hospital_mortality",
  "discharged_alive_within_7d"
))

variable_labels <- c(
  age = "Age",
  female = "Female sex",
  m12_ph = "Most recent paired pH by 12 h",
  m12_pco2 = "Most recent paired PaCO2 by 12 h",
  m12_hr_median_6_12h = "Median heart rate during (6,12] h",
  m12_rr_last_by_12h = "Last respiratory rate by 12 h",
  m12_spo2_median_6_12h = "Median SpO2 during (6,12] h",
  m12_gcs_last_by_12h = "Last complete GCS by 12 h",
  m12_bun_last_by_12h = "Last BUN from -6 to +12 h",
  imv_status_12h = "Ongoing IMV at 12 h",
  m24_ph = "Most recent paired pH by 24 h",
  m24_pco2 = "Most recent paired PaCO2 by 24 h",
  m24_hr_median_12_24h = "Median heart rate during (12,24] h",
  m24_rr_last_by_24h = "Last respiratory rate by 24 h",
  m24_spo2_median_12_24h = "Median SpO2 during (12,24] h",
  m24_gcs_last_by_24h = "Last complete GCS by 24 h",
  m24_bun_last_by_24h = "Last BUN from -6 to +24 h",
  imv_status_24h = "Ongoing IMV at 24 h"
)

# -----------------------------
# 4. General utility functions
# -----------------------------
safe_numeric <- function(x) {
  if (is.numeric(x)) return(as.numeric(x))
  x_chr <- trimws(as.character(x))
  x_chr[x_chr %in% c("", "NA", "NaN", "NULL", "null", "Inf", "-Inf")] <- NA_character_
  suppressWarnings(as.numeric(x_chr))
}

numeric_missing <- function(x) {
  z <- safe_numeric(x)
  is.na(z) | !is.finite(z)
}

normalize_column_names <- function(df) {
  nm <- tolower(trimws(names(df)))
  nm <- gsub("[^a-z0-9]+", "_", nm)
  nm <- gsub("_+", "_", nm)
  nm <- gsub("^_|_$", "", nm)
  names(df) <- make.unique(nm, sep = "_")
  df
}

check_required_columns <- function(df, required_cols, dataset_name) {
  missing_cols <- setdiff(required_cols, names(df))
  if (length(missing_cols) > 0L) {
    stop(
      dataset_name,
      " is missing required columns: ",
      paste(missing_cols, collapse = ", ")
    )
  }
}

validate_binary_columns <- function(df, variables, dataset_name) {
  for (v in intersect(variables, names(df))) {
    z <- safe_numeric(df[[v]])
    invalid <- sort(unique(z[!is.na(z) & !(z %in% c(0, 1))]))
    if (length(invalid) > 0L) {
      stop(
        dataset_name,
        " contains non-binary values in ",
        v,
        ": ",
        paste(invalid, collapse = ", ")
      )
    }
    df[[v]] <- ifelse(is.na(z), NA_integer_, as.integer(z))
  }
  df
}

harmonize_dataset <- function(df, dataset_name) {
  df <- normalize_column_names(df)

  # The revised L24 files use gcs_last_12h and gcs_last_24h.
  gcs_aliases <- c(
    "gcs_last_12h" = "m12_gcs_last_by_12h",
    "gcs_last_24h" = "m24_gcs_last_by_24h",
    "gcs_last_by_12h" = "m12_gcs_last_by_12h",
    "gcs_last_by_24h" = "m24_gcs_last_by_24h"
  )

  for (old_name in names(gcs_aliases)) {
    new_name <- unname(gcs_aliases[old_name])
    if (old_name %in% names(df) && !(new_name %in% names(df))) {
      names(df)[names(df) == old_name] <- new_name
    }
  }

  if (!("female" %in% names(df))) {
    if (!("gender" %in% names(df))) {
      stop(dataset_name, " is missing female and gender.")
    }
    g <- tolower(trimws(as.character(df$gender)))
    df$female <- NA_integer_
    df$female[g %in% c("f", "female", "woman")] <- 1L
    df$female[g %in% c("m", "male", "man")] <- 0L
  }

  numeric_candidates <- unique(c(
    "landmark_hour",
    "information_cutoff_hour",
    all_predictors,
    support_vars,
    measurement_process_vars,
    outcome_var,
    "death_28d_after_landmark",
    "death_7d_after_landmark",
    "hospital_mortality",
    "discharged_alive_within_7d",
    "hospitalid"
  ))

  for (v in intersect(numeric_candidates, names(df))) {
    df[[v]] <- safe_numeric(df[[v]])
  }

  df <- validate_binary_columns(df, all_binary_vars, dataset_name)
  df
}

handle_duplicates <- function(df, key_cols, dataset_name) {
  check_required_columns(df, key_cols, dataset_name)
  dup <- df %>% count(across(all_of(key_cols)), name = "n") %>% filter(n > 1L)
  if (nrow(dup) > 0L) {
    write.csv(
      dup,
      file.path(audit_dir, paste0(dataset_name, "_duplicate_keys.csv")),
      row.names = FALSE
    )
    stop(dataset_name, " contains duplicate landmark rows.")
  }
  df
}

clip_prob <- function(p, eps = 1e-6) {
  p <- as.numeric(p)
  p[p < eps] <- eps
  p[p > 1 - eps] <- 1 - eps
  p
}

make_stratified_foldid <- function(y, k = 10L, seed = 2026L) {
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

make_grouped_stratified_foldid <- function(y, group, k = 10L, seed = 2026L) {
  y <- as.integer(y)
  group <- as.character(group)
  group_df <- data.frame(group = group, y = y, stringsAsFactors = FALSE) %>%
    group_by(group) %>%
    summarise(y = first(y), .groups = "drop")

  group_fold <- make_stratified_foldid(group_df$y, k = k, seed = seed)
  fold_map <- setNames(group_fold, group_df$group)
  as.integer(fold_map[group])
}

quantile_safe <- function(x, p) {
  if (all(is.na(x))) return(NA_real_)
  as.numeric(stats::quantile(x, probs = p, na.rm = TRUE, names = FALSE, type = 6))
}

# -----------------------------
# 5. Data-quality and reporting helpers
# -----------------------------
missingness_table <- function(df, variables, dataset_name) {
  data.frame(
    dataset = dataset_name,
    variable = variables,
    display_name = unname(variable_labels[variables]),
    missing_n = vapply(variables, function(v) sum(numeric_missing(df[[v]])), numeric(1)),
    missing_rate = vapply(variables, function(v) mean(numeric_missing(df[[v]])), numeric(1)),
    stringsAsFactors = FALSE
  )
}

physiological_range_check <- function(df, dataset_name) {
  checks <- list(
    age = c(18, 110),
    m12_ph = c(6.5, 8.0),
    m24_ph = c(6.5, 8.0),
    m12_pco2 = c(10, 200),
    m24_pco2 = c(10, 200),
    m12_hr_median_6_12h = c(20, 250),
    m24_hr_median_12_24h = c(20, 250),
    m12_rr_last_by_12h = c(2, 80),
    m24_rr_last_by_24h = c(2, 80),
    m12_spo2_median_6_12h = c(40, 100),
    m24_spo2_median_12_24h = c(40, 100),
    m12_gcs_last_by_12h = c(3, 15),
    m24_gcs_last_by_24h = c(3, 15),
    m12_bun_last_by_12h = c(1, 250),
    m24_bun_last_by_24h = c(1, 250)
  )

  bind_rows(lapply(names(checks), function(v) {
    if (!(v %in% names(df))) return(NULL)
    z <- safe_numeric(df[[v]])
    lo <- checks[[v]][1]
    hi <- checks[[v]][2]
    data.frame(
      dataset = dataset_name,
      variable = v,
      lower_qc_bound = lo,
      upper_qc_bound = hi,
      nonmissing_n = sum(!is.na(z)),
      below_bound_n = sum(z < lo, na.rm = TRUE),
      above_bound_n = sum(z > hi, na.rm = TRUE),
      observed_min = ifelse(all(is.na(z)), NA_real_, min(z, na.rm = TRUE)),
      observed_max = ifelse(all(is.na(z)), NA_real_, max(z, na.rm = TRUE)),
      action = "QC only; no winsorization or truncation applied",
      stringsAsFactors = FALSE
    )
  }))
}

check_outcome_logic <- function(df, dataset_name) {
  required <- c(
    "death_7d_after_landmark",
    "death_28d_after_landmark",
    "hospital_mortality",
    "discharged_alive_within_7d"
  )
  check_required_columns(df, required, dataset_name)

  bad_7_28 <- which(df$death_7d_after_landmark > df$death_28d_after_landmark)
  bad_28_hosp <- which(df$death_28d_after_landmark > df$hospital_mortality)
  bad_death_discharge <- which(
    df$death_7d_after_landmark == 1L &
      df$discharged_alive_within_7d == 1L
  )

  if (length(bad_7_28) + length(bad_28_hosp) + length(bad_death_discharge) > 0L) {
    stop(dataset_name, " has inconsistent outcome indicators.")
  }
  invisible(TRUE)
}

measurement_process_summary <- function(df, dataset_name) {
  vars <- intersect(measurement_process_vars, names(df))
  bind_rows(lapply(vars, function(v) {
    z <- safe_numeric(df[[v]])
    is_binary <- v %in% all_binary_vars
    data.frame(
      dataset = dataset_name,
      variable = v,
      nonmissing_n = sum(!is.na(z)),
      missing_n = sum(is.na(z)),
      mean_or_proportion = ifelse(
        all(is.na(z)),
        NA_real_,
        mean(z, na.rm = TRUE)
      ),
      median = ifelse(
        is_binary || all(is.na(z)),
        NA_real_,
        median(z, na.rm = TRUE)
      ),
      q1 = ifelse(
        is_binary || all(is.na(z)),
        NA_real_,
        quantile_safe(z, 0.25)
      ),
      q3 = ifelse(
        is_binary || all(is.na(z)),
        NA_real_,
        quantile_safe(z, 0.75)
      ),
      stringsAsFactors = FALSE
    )
  }))
}

# -----------------------------
# 6. MICE helpers
# -----------------------------
prepare_mice_data <- function(df, variables, outcome, dataset_name) {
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

build_mice_specification <- function(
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

complete_mice_as_numeric <- function(mids_object, imputation_number, outcome) {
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

check_mi_completed <- function(mice_data, mids_object, completed, variables,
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

run_mice_imputation <- function(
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

run_model_specific_mice <- function(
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

# -----------------------------
# 7. Explicitly frozen ridge preprocessing and model fitting
# -----------------------------
make_numeric_matrix <- function(df, predictors, context = "data") {
  check_required_columns(df, predictors, context)
  x <- as.matrix(df[, predictors, drop = FALSE])
  storage.mode(x) <- "double"
  if (any(!is.finite(x))) {
    stop(context, " contains missing/non-finite predictor values.")
  }
  x
}

standardize_from_training <- function(x) {
  center <- colMeans(x)
  scale <- apply(x, 2, stats::sd)
  scale[!is.finite(scale) | scale == 0] <- 1
  x_std <- sweep(sweep(x, 2, center, "-"), 2, scale, "/")
  list(x = x_std, center = center, scale = scale)
}

apply_standardization <- function(x, center, scale) {
  missing_features <- setdiff(names(center), colnames(x))
  if (length(missing_features) > 0L) {
    stop("Prediction matrix is missing features: ", paste(missing_features, collapse = ", "))
  }
  x <- x[, names(center), drop = FALSE]
  sweep(sweep(x, 2, center, "-"), 2, scale, "/")
}

fit_ridge_complete <- function(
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

predict_ridge_complete <- function(fit, new_df) {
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

fit_mi_model_set <- function(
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

fit_all_mi_models <- function(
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

predict_mi_model_set <- function(model_set, completed_new_list) {
  if (length(completed_new_list) == 0L) stop("No completed prediction datasets supplied.")

  prediction_matrix <- do.call(cbind, lapply(model_set$fits, function(fit) {
    do.call(cbind, lapply(completed_new_list, function(d) {
      predict_ridge_complete(fit, d)
    }))
  }))

  clip_prob(rowMeans(prediction_matrix))
}

extract_mi_preprocessing_audit <- function(model_sets) {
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

extract_mi_coefficients <- function(model_sets) {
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

# -----------------------------
# 8. Performance and curve functions
# -----------------------------
calc_metrics <- function(y_true, pred_prob) {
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

calc_incremental_metrics <- function(metric_matrix) {
  c(
    Delta_AUC = metric_matrix["M24_L24", "AUC"] - metric_matrix["M12_L24", "AUC"],
    Delta_AUPRC = metric_matrix["M24_L24", "AUPRC"] - metric_matrix["M12_L24", "AUPRC"],
    Brier_reduction = metric_matrix["M12_L24", "Brier"] - metric_matrix["M24_L24", "Brier"],
    Delta_Scaled_Brier = metric_matrix["M24_L24", "Scaled_Brier"] - metric_matrix["M12_L24", "Scaled_Brier"]
  )
}

roc_curve_on_grid <- function(y, pred, fpr_grid = roc_fpr_grid) {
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

fit_calibration_curve <- function(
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

metrics_from_prediction_list <- function(y, prediction_list) {
  mat <- do.call(rbind, lapply(prediction_list, function(p) calc_metrics(y, p)))
  rownames(mat) <- names(prediction_list)
  mat
}

curves_from_prediction_list <- function(y, prediction_list) {
  list(
    roc = lapply(prediction_list, function(p) roc_curve_on_grid(y, p)),
    calibration = lapply(prediction_list, function(p) fit_calibration_curve(y, p))
  )
}

# -----------------------------
# 9. Generic checkpointed batch runner
# -----------------------------
recover_checkpoint <- function(path) {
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

save_checkpoint <- function(x, path) {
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

run_checkpointed_batches <- function(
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

# -----------------------------
# 10. Read, harmonize, and lock the L24 risk sets
# -----------------------------
if (!file.exists(file.path(r0_dir,"R0_PASS.txt")) ||
    !identical(readLines(file.path(r0_dir,"R0_PASS.txt"),n=1L,warn=FALSE),"R0 PASS"))
  stop("R0_PASS.txt missing or invalid; run and verify R0 first")
if (!file.exists(mimic_file)) stop("MIMIC file not found: ", mimic_file)
if (!file.exists(eicu_file)) stop("eICU file not found: ", eicu_file)

# Checkpoints must never be silently reused with different data or settings.
run_signature <- list(
  version = script_version,
  public_release_revision = public_release_revision,
  reference_engine_md5 = engine_reference_md5,
  analysis_mode = analysis_mode,
  source_md5 = as.character(tools::md5sum(c(mimic_file, eicu_file))),
  predictor_spec = model_specs,
  mice_m = mice_m,
  mice_maxit = mice_maxit,
  mice_donors = mice_donors,
  mice_include_outcome_in_mimic = mice_include_outcome_in_mimic,
  mice_include_outcome_in_eicu = mice_include_outcome_in_eicu,
  nfolds_final = nfolds_final,
  nfolds_bootstrap = nfolds_bootstrap,
  lambda_choice = lambda_choice,
  n_boot_internal = n_boot_internal,
  n_boot_external = n_boot_external,
  n_boot_deployment_internal = n_boot_deployment_internal,
  n_boot_deployment_external = n_boot_deployment_external,
  seed_main = seed_main,
  primary_landmark = primary_landmark,
  outcome_var = outcome_var,
  R_version = R.version.string,
  platform = R.version$platform,
  RNG = RNGkind(),
  packages = vapply(packages, function(p) as.character(utils::packageVersion(p)), character(1))
)
manifest_path <- file.path(checkpoint_dir, "run_signature_L24.rds")
recover_checkpoint(manifest_path)
if (file.exists(manifest_path)) {
  previous_signature <- readRDS(manifest_path)
  if (!identical(previous_signature, run_signature)) {
    stop("Input files or analysis settings changed since the checkpoint was created. ",
         "To restart deliberately, set COPD_R2_RESTART_CHECKPOINTS=1, rerun, ",
         "then restore it to 0 before any resume. Old pre-public checkpoints require a fresh run.")
  }
} else {
  old_checkpoints <- list.files(checkpoint_dir, pattern = "[.]rds$", full.names = TRUE)
  if (length(old_checkpoints) > 0L) {
    stop("Unidentified old checkpoints found; set COPD_R2_RESTART_CHECKPOINTS=1 to restart safely.")
  }
  save_checkpoint(run_signature, manifest_path)
}

# R0 is the single validated data entry point. Do not feed A-E variables to MI.
load_r0_master <- function(path, db, n, p, ids, events) {
  d <- readRDS(path)
  if (!is.data.frame(d) || nrow(d) != n || ncol(d) != p || anyDuplicated(names(d)))
    stop(db, ": wrong R0 master dimensions or duplicate headers")
  if (!identical(attr(d,"R0_version"), "R0_FINAL_SCHEMA_20261129_v1") ||
      !identical(attr(d,"cohort"), db) || !identical(attr(d,"model_specs"), model_specs) ||
      !identical(attr(d,"outcome_var"), outcome_var)) stop(db, ": R0 metadata mismatch")
  check_required_columns(d, c(ids, outcome_var, all_predictors), db)
  if (anyNA(d[ids]) || anyDuplicated(d[ids]) || anyDuplicated(d[[ids[1]]]) ||
      anyDuplicated(d[[ids[3]]])) stop(db, ": invalid or duplicate original IDs")
  y <- safe_numeric(d[[outcome_var]])
  if (anyNA(y) || any(!y %in% c(0,1)) || sum(y) != events)
    stop(db, ": primary outcome mismatch")
  if (anyNA(d$landmark_hour) || any(d$landmark_hour != 24L)) stop(db, ": not the common L24 risk set")
  # R0 appended aliases for GCS; they must be identical to their original values.
  for (pair in list(c("gcs_last_12h","m12_gcs_last_by_12h"),c("gcs_last_24h","m24_gcs_last_by_24h"))) {
    if (!all(pair %in% names(d)) || !identical(safe_numeric(d[[pair[1]]]), safe_numeric(d[[pair[2]]])))
      stop(db, ": GCS alias differs from original")
  }
  # Explicitly subset only fields needed by original primary analysis and audits.
  # Preserve original row order; no sorting or join here.
  keep <- unique(c(ids, "hospitalid", "landmark_hour", "cohort_n_qc",
    "eligibility_ph", "eligibility_pco2", all_predictors, support_vars,
    measurement_process_vars, outcome_var, "death_7d_after_landmark",
    "hospital_mortality", "discharged_alive_within_7d"))
  d[, intersect(keep,names(d)), drop=FALSE]
}
mimic_raw <- load_r0_master(mimic_file,"MIMIC",1009L,723L,
                            c("subject_id","hadm_id","stay_id"),201L)
eicu_raw <- load_r0_master(eicu_file,"EICU",2112L,1147L,
                           c("uniquepid","patienthealthsystemstayid","patientunitstayid"),249L)

mimic_raw <- harmonize_dataset(mimic_raw, "MIMIC_IV")
eicu_raw <- harmonize_dataset(eicu_raw, "eICU_CRD")

required_common <- unique(c(
  "landmark_hour",
  outcome_var,
  all_predictors,
  support_vars,
  "death_28d_after_landmark",
  "death_7d_after_landmark",
  "hospital_mortality",
  "discharged_alive_within_7d"
))

check_required_columns(mimic_raw, c("stay_id", required_common), "MIMIC-IV")
check_required_columns(eicu_raw, c("patientunitstayid", "hospitalid", required_common), "eICU-CRD")

mimic_raw <- handle_duplicates(mimic_raw, c("stay_id", "landmark_hour"), "MIMIC_IV")
eicu_raw <- handle_duplicates(eicu_raw, c("patientunitstayid", "landmark_hour"), "eICU_CRD")

mimic_24h <- mimic_raw %>%
  filter(landmark_hour == primary_landmark, !is.na(.data[[outcome_var]])) %>%
  mutate(
    !!outcome_var := as.integer(.data[[outcome_var]]),
    source_row_id = row_number()
  )

eicu_24h <- eicu_raw %>%
  filter(landmark_hour == primary_landmark, !is.na(.data[[outcome_var]])) %>%
  mutate(
    !!outcome_var := as.integer(.data[[outcome_var]]),
    source_row_id = row_number()
  )

if (nrow(mimic_24h) == 0L || nrow(eicu_24h) == 0L) stop("Empty L24 risk set.")
if (!all(mimic_24h[[outcome_var]] %in% c(0L, 1L))) stop("Invalid MIMIC outcome.")
if (!all(eicu_24h[[outcome_var]] %in% c(0L, 1L))) stop("Invalid eICU outcome.")
if (any(is.na(eicu_24h$hospitalid))) stop("Missing eICU hospitalid values; cluster bootstrap cannot proceed.")

check_outcome_logic(mimic_24h, "MIMIC-IV")
check_outcome_logic(eicu_24h, "eICU-CRD")

# Strict input locks: catch wrong (old n=1509) or accidentally edited files.
validate_locked_abg_cohort <- function(df, dataset_name, expected_n, expected_events) {
  if (nrow(df) != expected_n) {
    stop(dataset_name, ": expected ", expected_n, " L24 rows, found ", nrow(df), ".")
  }
  actual_events <- sum(df[[outcome_var]] == 1L)
  if (actual_events != expected_events) {
    stop(dataset_name, ": expected ", expected_events,
         " deaths after L24, found ", actual_events, ".")
  }
  if (any(is.na(df$landmark_hour)) || any(df$landmark_hour != 24L)) {
    stop(dataset_name, ": non-24h landmark rows found.")
  }
  check_required_columns(df, c("eligibility_ph", "eligibility_pco2"), dataset_name)
  ph <- safe_numeric(df$eligibility_ph)
  pco2 <- safe_numeric(df$eligibility_pco2)
  if (any(!is.finite(ph)) || any(!is.finite(pco2)) ||
      any(ph >= 7.35) || any(pco2 <= 45)) {
    stop(dataset_name, ": failed locked baseline blood-gas pH/PaCO2 eligibility QC.")
  }
  if ("cohort_n_qc" %in% names(df)) {
    n_qc <- safe_numeric(df$cohort_n_qc)
    if (any(!is.finite(n_qc)) || any(n_qc != expected_n)) {
      stop(dataset_name, ": cohort_n_qc differs from expected ", expected_n, ".")
    }
  }
  invisible(TRUE)
}
validate_locked_abg_cohort(mimic_24h, "MIMIC-IV", expected_mimic_n, expected_mimic_events)
validate_locked_abg_cohort(eicu_24h, "eICU-CRD", expected_eicu_n, expected_eicu_events)
# Original missingness and IMV counts are snapshot guards (not data editing).
expected_missing <- list(MIMIC=c(0,0,0,0,4,3,7,6,35,0, 0,0,0,0,3,3,4,3,3,0),
                         EICU=c(0,0,0,0,32,231,44,660,243,0, 0,0,0,0,26,215,38,570,58,0))
for (db in names(expected_missing)) {
  d <- if(db=="MIMIC") mimic_24h else eicu_24h
  observed <- vapply(unlist(model_specs,use.names=FALSE),function(v)sum(numeric_missing(d[[v]])),numeric(1))
  if (!identical(unname(as.numeric(observed)), as.numeric(expected_missing[[db]])))
    stop(db, ": original predictor missingness differs from locked R0 snapshot")
  expected_imv <- if(db=="MIMIC") c(503,382) else c(520,453)
  if (!identical(as.numeric(c(sum(d$imv_status_12h),sum(d$imv_status_24h))),expected_imv))
    stop(db, ": original IMV differs from locked R0 snapshot")
}
cat("MIMIC-IV L24 28-day events: ", sum(mimic_24h[[outcome_var]]), " / ", nrow(mimic_24h), "\n", sep = "")
cat("eICU-CRD L24 28-day events: ", sum(eicu_24h[[outcome_var]]), " / ", nrow(eicu_24h), "\n", sep = "")

cohort_check <- data.frame(
  dataset = c("MIMIC-IV development", "eICU-CRD external validation"),
  landmark = "L24",
  n = c(nrow(mimic_24h), nrow(eicu_24h)),
  events = c(sum(mimic_24h[[outcome_var]]), sum(eicu_24h[[outcome_var]])),
  event_rate = c(mean(mimic_24h[[outcome_var]]), mean(eicu_24h[[outcome_var]])),
  stringsAsFactors = FALSE
)
write.csv(cohort_check, file.path(audit_dir, "cohort_check_L24.csv"), row.names = FALSE)
write.csv(
  data.frame(
    dataset = c("MIMIC-IV", "eICU-CRD"),
    input_file = c(mimic_file, eicu_file),
    md5 = as.character(tools::md5sum(c(mimic_file, eicu_file))),
    mode = analysis_mode,
    stringsAsFactors = FALSE
  ),
  file.path(audit_dir, "input_file_md5_L24.csv"), row.names = FALSE
)

missingness <- bind_rows(
  missingness_table(mimic_24h, all_predictors, "MIMIC-IV development"),
  missingness_table(eicu_24h, all_predictors, "eICU-CRD external validation")
)
write.csv(missingness, file.path(audit_dir, "missingness_before_imputation_L24.csv"), row.names = FALSE)

range_qc <- bind_rows(
  physiological_range_check(mimic_24h, "MIMIC-IV development"),
  physiological_range_check(eicu_24h, "eICU-CRD external validation")
)
write.csv(range_qc, file.path(audit_dir, "physiological_range_QC_L24.csv"), row.names = FALSE)

measurement_process <- bind_rows(
  measurement_process_summary(mimic_24h, "MIMIC-IV development"),
  measurement_process_summary(eicu_24h, "eICU-CRD external validation")
)
write.csv(measurement_process, file.path(tables_dir, "blood_gas_measurement_process_L24.csv"), row.names = FALSE)

# Explicit preprocessing audit for reviewer issue 6.
preprocessing_rules <- data.frame(
  component = c(
    "Units",
    "Binary coding",
    "Outlier handling",
    "Winsorization",
    "Log transformation",
    "Centering and scaling",
    "Penalty selection",
    "Model coefficients",
    "Primary external missing-data handling"
  ),
  locked_rule = c(
    "Source extraction is expected to provide age in years, PaCO2 in mmHg, HR in beats/min, RR in breaths/min, SpO2 in percent, GCS 3-15, and BUN in mg/dL; no database-specific unit conversion is performed in this R script.",
    "Female and IMV indicators are coded 0/1 with 0 as the reference.",
    "Physiological range checks are reported; values are not automatically truncated.",
    "None.",
    "None.",
    "For every MIMIC imputation-specific ridge model, means and SDs are estimated in that MIMIC development dataset, stored in the fitted object, and applied unchanged to eICU.",
    "Lambda is selected only in MIMIC-IV using stratified 10-fold CV and retained for external prediction.",
    "Intercepts and coefficients are estimated only in MIMIC-IV and retained for external prediction.",
    "For both MIMIC and eICU, the observed outcome is excluded from MICE imputation predictor matrices. Primary eICU cohort-level imputation is not a fully frozen point-of-care pipeline."
  ),
  stringsAsFactors = FALSE
)
write.csv(preprocessing_rules, file.path(audit_dir, "preprocessing_rules_L24.csv"), row.names = FALSE)

cat("Locked L24 cohorts:\n")
print(cohort_check)

# -----------------------------
# 11. Full-cohort primary MICE and MIMIC model fitting
# -----------------------------
cat("\nRunning full-cohort model-specific MICE...\n")

mimic_mi <- run_model_specific_mice(
  df = mimic_24h,
  specs = model_specs,
  outcome = outcome_var,
  dataset_name = "MIMIC-IV development",
  seed = seed_main + 1000L,
  include_outcome_as_predictor = mice_include_outcome_in_mimic,
  print_flag = TRUE
)

eicu_mi <- run_model_specific_mice(
  df = eicu_24h,
  specs = model_specs,
  outcome = outcome_var,
  dataset_name = "eICU-CRD retrospective external validation",
  seed = seed_main + 2000L,
  include_outcome_as_predictor = mice_include_outcome_in_eicu,
  print_flag = TRUE
)

# Verify zero outcome leakage in BOTH cohorts and BOTH models.
for (model_name in names(model_specs)) {
  for (dataset_name in c("MIMIC-IV", "eICU-CRD")) {
    mi_object <- if (dataset_name == "MIMIC-IV") {
      mimic_mi[[model_name]]
    } else {
      eicu_mi[[model_name]]
    }
    outcome_column <- mi_object$predictor_matrix[, outcome_var]
    if (any(outcome_column != 0)) {
      stop("Outcome leakage in ", dataset_name, " MICE matrix: ", model_name)
    }
  }
}

for (model_name in names(model_specs)) {
  saveRDS(mimic_mi[[model_name]]$mids, file.path(models_dir, paste0("MICE_MIMIC_", model_name, "_L24.rds")))
  saveRDS(eicu_mi[[model_name]]$mids, file.path(models_dir, paste0("MICE_eICU_", model_name, "_L24.rds")))

  write.csv(
    as.data.frame(mimic_mi[[model_name]]$predictor_matrix),
    file.path(audit_dir, paste0("MICE_predictor_matrix_MIMIC_", model_name, "_L24.csv")),
    row.names = TRUE
  )
  write.csv(
    as.data.frame(eicu_mi[[model_name]]$predictor_matrix),
    file.path(audit_dir, paste0("MICE_predictor_matrix_eICU_", model_name, "_L24.csv")),
    row.names = TRUE
  )

  if (!is.null(mimic_mi[[model_name]]$logged_events)) {
    write.csv(
      mimic_mi[[model_name]]$logged_events,
      file.path(audit_dir, paste0("MICE_logged_events_MIMIC_", model_name, "_L24.csv")),
      row.names = FALSE
    )
  }
  if (!is.null(eicu_mi[[model_name]]$logged_events)) {
    write.csv(
      eicu_mi[[model_name]]$logged_events,
      file.path(audit_dir, paste0("MICE_logged_events_eICU_", model_name, "_L24.csv")),
      row.names = FALSE
    )
  }
}

mimic_completed_by_model <- lapply(mimic_mi, function(x) x$completed)
eicu_completed_by_model <- lapply(eicu_mi, function(x) x$completed)

y_mimic <- as.integer(mimic_24h[[outcome_var]])
y_eicu <- as.integer(eicu_24h[[outcome_var]])

foldid_full <- make_stratified_foldid(y_mimic, k = nfolds_final, seed = seed_main + 3000L)

locked_mi_models <- fit_all_mi_models(
  imputed_data_by_model = mimic_completed_by_model,
  specs = model_specs,
  outcome = outcome_var,
  foldid = foldid_full,
  lambda_choice = lambda_choice
)

saveRDS(locked_mi_models, file.path(models_dir, "primary_MI_locked_MIMIC_models_L24.rds"))

write.csv(
  extract_mi_preprocessing_audit(locked_mi_models),
  file.path(audit_dir, "primary_MI_MIMIC_preprocessing_by_imputation_L24.csv"),
  row.names = FALSE
)
write.csv(
  extract_mi_coefficients(locked_mi_models),
  file.path(audit_dir, "primary_MI_MIMIC_coefficients_by_imputation_L24.csv"),
  row.names = FALSE
)

pred_mimic_apparent <- lapply(names(model_specs), function(model_name) {
  predict_mi_model_set(
    locked_mi_models[[model_name]],
    mimic_completed_by_model[[model_name]]
  )
})
names(pred_mimic_apparent) <- names(model_specs)

pred_eicu_point <- lapply(names(model_specs), function(model_name) {
  predict_mi_model_set(
    locked_mi_models[[model_name]],
    eicu_completed_by_model[[model_name]]
  )
})
names(pred_eicu_point) <- names(model_specs)

apparent_metric_matrix <- metrics_from_prediction_list(y_mimic, pred_mimic_apparent)
apparent_curves <- curves_from_prediction_list(y_mimic, pred_mimic_apparent)
apparent_incremental <- calc_incremental_metrics(apparent_metric_matrix)

external_point_metric_matrix <- metrics_from_prediction_list(y_eicu, pred_eicu_point)
external_point_curves <- curves_from_prediction_list(y_eicu, pred_eicu_point)
external_point_incremental <- calc_incremental_metrics(external_point_metric_matrix)

# Exact fit/completion signature to protect restarted checkpoint runs.
fit_identity <- list(
  parameters=extract_mi_coefficients(locked_mi_models),
  preprocessing=extract_mi_preprocessing_audit(locked_mi_models),
  foldid=foldid_full, mimic=mimic_completed_by_model, eicu=eicu_completed_by_model,
  prediction_mimic=pred_mimic_apparent, prediction_eicu=pred_eicu_point)
fit_manifest <- file.path(checkpoint_dir,"full_fit_identity_L24.rds")
recover_checkpoint(fit_manifest)
if(file.exists(fit_manifest)) {
  if(!identical(readRDS(fit_manifest), fit_identity))
    stop("Full fit/completions changed since checkpoint creation. Restart checkpoints explicitly.")
} else {
  if(any(file.exists(file.path(checkpoint_dir,c("primary_internal_bootstrap_L24.rds","primary_external_cluster_bootstrap_L24.rds")))))
    stop("Bootstrap checkpoint exists without full-fit identity; restart required")
  save_checkpoint(fit_identity,fit_manifest)
}
rm(fit_identity)

# Save patient-level point predictions for audit and later analyses.
mimic_prediction_ids <- intersect(c("subject_id", "hadm_id", "stay_id", "landmark_hour"), names(mimic_24h))
eicu_prediction_ids <- intersect(c("uniquepid", "patienthealthsystemstayid", "patientunitstayid", "hospitalid", "landmark_hour"), names(eicu_24h))

mimic_predictions <- mimic_24h[, mimic_prediction_ids, drop = FALSE]
mimic_predictions$y_true <- y_mimic
mimic_predictions$pred_M12_L24_apparent <- pred_mimic_apparent$M12_L24
mimic_predictions$pred_M24_L24_apparent <- pred_mimic_apparent$M24_L24
write.csv(mimic_predictions, file.path(audit_dir, "MIMIC_apparent_predictions_for_internal_correction_L24.csv"), row.names = FALSE)

eicu_predictions <- eicu_24h[, eicu_prediction_ids, drop = FALSE]
eicu_predictions$y_true <- y_eicu
eicu_predictions$pred_M12_L24 <- pred_eicu_point$M12_L24
eicu_predictions$pred_M24_L24 <- pred_eicu_point$M24_L24
write.csv(eicu_predictions, file.path(audit_dir, "eICU_primary_MI_predictions_L24.csv"), row.names = FALSE)

# -----------------------------
# 12. Primary internal bootstrap with MICE repeated in every resample
# -----------------------------
internal_bootstrap_one <- function(iteration) {
  tryCatch({
    set.seed(seed_main + 100000L + iteration)
    n <- nrow(mimic_24h)
    idx <- sample(seq_len(n), size = n, replace = TRUE)
    boot_data <- mimic_24h[idx, , drop = FALSE]
    y_boot <- as.integer(boot_data[[outcome_var]])

    if (length(unique(y_boot)) < 2L) stop("Bootstrap sample contains one outcome class.")

    foldid_boot <- make_grouped_stratified_foldid(
      y = y_boot,
      group = idx,
      k = nfolds_bootstrap,
      seed = seed_main + 200000L + iteration
    )

    boot_mi <- run_model_specific_mice(
      df = boot_data,
      specs = model_specs,
      outcome = outcome_var,
      dataset_name = paste0("MIMIC internal bootstrap ", iteration),
      seed = seed_main + 300000L + iteration * 10L,
      include_outcome_as_predictor = mice_include_outcome_in_mimic,
      print_flag = FALSE
    )

    boot_completed <- lapply(boot_mi, function(x) x$completed)

    boot_models <- fit_all_mi_models(
      imputed_data_by_model = boot_completed,
      specs = model_specs,
      outcome = outcome_var,
      foldid = foldid_boot,
      lambda_choice = lambda_choice
    )

    pred_train <- lapply(names(model_specs), function(model_name) {
      predict_mi_model_set(boot_models[[model_name]], boot_completed[[model_name]])
    })
    names(pred_train) <- names(model_specs)

    pred_test <- lapply(names(model_specs), function(model_name) {
      predict_mi_model_set(boot_models[[model_name]], mimic_completed_by_model[[model_name]])
    })
    names(pred_test) <- names(model_specs)

    metric_train <- metrics_from_prediction_list(y_boot, pred_train)
    metric_test <- metrics_from_prediction_list(y_mimic, pred_test)
    curves_train <- curves_from_prediction_list(y_boot, pred_train)
    curves_test <- curves_from_prediction_list(y_mimic, pred_test)

    list(
      ok = TRUE,
      iteration = iteration,
      metric_train = metric_train,
      metric_test = metric_test,
      incremental_train = calc_incremental_metrics(metric_train),
      incremental_test = calc_incremental_metrics(metric_test),
      roc_train = curves_train$roc,
      roc_test = curves_test$roc,
      calibration_train = curves_train$calibration,
      calibration_test = curves_test$calibration
    )
  }, error = function(e) {
    list(ok = FALSE, iteration = iteration, error = conditionMessage(e))
  })
}

internal_checkpoint <- file.path(checkpoint_dir, "primary_internal_bootstrap_L24.rds")
internal_results_all <- run_checkpointed_batches(
  indices = seq_len(n_boot_internal),
  worker_fun = internal_bootstrap_one,
  checkpoint_file = internal_checkpoint,
  batch_size = batch_size_internal,
  use_parallel = use_parallel,
  label = "Primary internal bootstrap"
)

internal_ok <- vapply(internal_results_all, function(x) isTRUE(x$ok), logical(1))
if (sum(internal_ok) < 0.95 * n_boot_internal) {
  failed <- internal_results_all[!internal_ok]
  failure_table <- bind_rows(lapply(failed, function(x) {
    data.frame(iteration = x$iteration, error = x$error, stringsAsFactors = FALSE)
  }))
  write.csv(failure_table, file.path(audit_dir, "primary_internal_bootstrap_failures_L24.csv"), row.names = FALSE)
  stop("Fewer than 95% of primary internal bootstrap iterations succeeded.")
}
internal_results <- internal_results_all[internal_ok]

metric_names <- colnames(apparent_metric_matrix)
model_names <- names(model_specs)

metric_optimism_array <- array(
  NA_real_,
  dim = c(length(internal_results), length(model_names), length(metric_names)),
  dimnames = list(NULL, model_names, metric_names)
)

incremental_names <- names(apparent_incremental)
incremental_optimism_matrix <- matrix(
  NA_real_,
  nrow = length(internal_results),
  ncol = length(incremental_names),
  dimnames = list(NULL, incremental_names)
)

roc_optimism_array <- array(
  NA_real_,
  dim = c(length(internal_results), length(model_names), length(roc_fpr_grid)),
  dimnames = list(NULL, model_names, NULL)
)

calibration_optimism_array <- array(
  NA_real_,
  dim = c(length(internal_results), length(model_names), length(calibration_risk_grid)),
  dimnames = list(NULL, model_names, NULL)
)

for (i in seq_along(internal_results)) {
  res <- internal_results[[i]]
  metric_optimism_array[i, , ] <- res$metric_train - res$metric_test
  incremental_optimism_matrix[i, ] <- res$incremental_train - res$incremental_test

  for (model_name in model_names) {
    roc_optimism_array[i, model_name, ] <- res$roc_train[[model_name]] - res$roc_test[[model_name]]
    calibration_optimism_array[i, model_name, ] <-
      res$calibration_train[[model_name]] - res$calibration_test[[model_name]]
  }
}

mean_metric_optimism <- apply(metric_optimism_array, c(2, 3), mean, na.rm = TRUE)
corrected_metric_matrix <- apparent_metric_matrix - mean_metric_optimism

mean_incremental_optimism <- colMeans(incremental_optimism_matrix, na.rm = TRUE)
corrected_incremental <- apparent_incremental - mean_incremental_optimism

corrected_roc <- lapply(model_names, function(model_name) {
  corrected <- apparent_curves$roc[[model_name]] -
    apply(roc_optimism_array[, model_name, , drop = FALSE], 3, mean, na.rm = TRUE)
  corrected <- pmin(1, pmax(0, corrected))
  corrected <- cummax(corrected)
  corrected[1] <- max(0, corrected[1])
  corrected[length(corrected)] <- 1
  corrected
})
names(corrected_roc) <- model_names

corrected_calibration <- lapply(model_names, function(model_name) {
  corrected <- apparent_curves$calibration[[model_name]] -
    apply(calibration_optimism_array[, model_name, , drop = FALSE], 3, mean, na.rm = TRUE)
  pmin(1, pmax(0, corrected))
})
names(corrected_calibration) <- model_names

internal_corrected_performance <- bind_rows(lapply(model_names, function(model_name) {
  data.frame(
    landmark = "L24",
    model = model_name,
    model_label = unname(model_labels[model_name]),
    metric = metric_names,
    estimate = as.numeric(corrected_metric_matrix[model_name, metric_names]),
    validation = "MIMIC-IV bootstrap optimism-corrected internal validation",
    bootstrap_resamples_requested = n_boot_internal,
    bootstrap_resamples_successful = length(internal_results),
    stringsAsFactors = FALSE
  )
}))

internal_corrected_incremental <- data.frame(
  landmark = "L24",
  comparison = "M24-L24 minus M12-L24",
  metric = names(corrected_incremental),
  estimate = as.numeric(corrected_incremental),
  interpretation = "Positive values favor M24-L24",
  validation = "MIMIC-IV bootstrap optimism-corrected internal validation",
  bootstrap_resamples_requested = n_boot_internal,
  bootstrap_resamples_successful = length(internal_results),
  stringsAsFactors = FALSE
)

write.csv(
  internal_corrected_performance,
  file.path(tables_dir, "primary_internal_optimism_corrected_performance_L24.csv"),
  row.names = FALSE
)
write.csv(
  internal_corrected_incremental,
  file.path(tables_dir, "primary_internal_optimism_corrected_incremental_L24.csv"),
  row.names = FALSE
)

# Apparent values are saved only for audit and are not manuscript-facing.
internal_audit <- bind_rows(lapply(model_names, function(model_name) {
  data.frame(
    model = model_name,
    metric = metric_names,
    apparent = as.numeric(apparent_metric_matrix[model_name, metric_names]),
    mean_optimism = as.numeric(mean_metric_optimism[model_name, metric_names]),
    optimism_corrected = as.numeric(corrected_metric_matrix[model_name, metric_names]),
    stringsAsFactors = FALSE
  )
}))
write.csv(internal_audit, file.path(audit_dir, "internal_apparent_optimism_corrected_audit_L24.csv"), row.names = FALSE)

saveRDS(
  list(
    metric_optimism_array = metric_optimism_array,
    incremental_optimism_matrix = incremental_optimism_matrix,
    roc_optimism_array = roc_optimism_array,
    calibration_optimism_array = calibration_optimism_array
  ),
  file.path(audit_dir, "primary_internal_optimism_draws_L24.rds")
)

# -----------------------------
# 13. Primary external hospital-cluster bootstrap with MICE repeated
# -----------------------------
external_bootstrap_one <- function(iteration) {
  tryCatch({
    clusters <- as.character(eicu_24h$hospitalid)
    unique_clusters <- unique(clusters)

    set.seed(seed_main + 400000L + iteration)
    sampled_clusters <- sample(unique_clusters, length(unique_clusters), replace = TRUE)
    idx <- unlist(lapply(sampled_clusters, function(cl) which(clusters == cl)), use.names = FALSE)

    boot_data <- eicu_24h[idx, , drop = FALSE]
    y_boot <- as.integer(boot_data[[outcome_var]])
    if (length(unique(y_boot)) < 2L) stop("External bootstrap sample contains one outcome class.")

    boot_mi <- run_model_specific_mice(
      df = boot_data,
      specs = model_specs,
      outcome = outcome_var,
      dataset_name = paste0("eICU cluster bootstrap ", iteration),
      seed = seed_main + 500000L + iteration * 10L,
      include_outcome_as_predictor = mice_include_outcome_in_eicu,
      print_flag = FALSE
    )
    boot_completed <- lapply(boot_mi, function(x) x$completed)

    pred_boot <- lapply(model_names, function(model_name) {
      predict_mi_model_set(locked_mi_models[[model_name]], boot_completed[[model_name]])
    })
    names(pred_boot) <- model_names

    metric_boot <- metrics_from_prediction_list(y_boot, pred_boot)
    curves_boot <- curves_from_prediction_list(y_boot, pred_boot)

    list(
      ok = TRUE,
      iteration = iteration,
      metric = metric_boot,
      incremental = calc_incremental_metrics(metric_boot),
      calibration = curves_boot$calibration
    )
  }, error = function(e) {
    list(ok = FALSE, iteration = iteration, error = conditionMessage(e))
  })
}

external_checkpoint <- file.path(checkpoint_dir, "primary_external_cluster_bootstrap_L24.rds")
external_results_all <- run_checkpointed_batches(
  indices = seq_len(n_boot_external),
  worker_fun = external_bootstrap_one,
  checkpoint_file = external_checkpoint,
  batch_size = batch_size_external,
  use_parallel = use_parallel,
  label = "Primary external cluster bootstrap"
)

external_ok <- vapply(external_results_all, function(x) isTRUE(x$ok), logical(1))
if (sum(external_ok) < 0.95 * n_boot_external) {
  failed <- external_results_all[!external_ok]
  failure_table <- bind_rows(lapply(failed, function(x) {
    data.frame(iteration = x$iteration, error = x$error, stringsAsFactors = FALSE)
  }))
  write.csv(failure_table, file.path(audit_dir, "primary_external_bootstrap_failures_L24.csv"), row.names = FALSE)
  stop("Fewer than 95% of primary external bootstrap iterations succeeded.")
}
external_results <- external_results_all[external_ok]

external_metric_array <- array(
  NA_real_,
  dim = c(length(external_results), length(model_names), length(metric_names)),
  dimnames = list(NULL, model_names, metric_names)
)
external_incremental_matrix <- matrix(
  NA_real_,
  nrow = length(external_results),
  ncol = length(incremental_names),
  dimnames = list(NULL, incremental_names)
)
external_calibration_array <- array(
  NA_real_,
  dim = c(length(external_results), length(model_names), length(calibration_risk_grid)),
  dimnames = list(NULL, model_names, NULL)
)

for (i in seq_along(external_results)) {
  res <- external_results[[i]]
  external_metric_array[i, , ] <- res$metric
  external_incremental_matrix[i, ] <- res$incremental
  for (model_name in model_names) {
    external_calibration_array[i, model_name, ] <- res$calibration[[model_name]]
  }
}

external_performance <- bind_rows(lapply(model_names, function(model_name) {
  bind_rows(lapply(metric_names, function(metric_name) {
    draws <- external_metric_array[, model_name, metric_name]
    data.frame(
      landmark = "L24",
      model = model_name,
      model_label = unname(model_labels[model_name]),
      metric = metric_name,
      estimate = external_point_metric_matrix[model_name, metric_name],
      lower_95CI = quantile_safe(draws, 0.025),
      upper_95CI = quantile_safe(draws, 0.975),
      validation = "eICU-CRD external validation with cohort-level MICE excluding the outcome",
      bootstrap = "Paired hospital-cluster bootstrap with outcome-excluded MICE repeated within each resample",
      bootstrap_resamples_requested = n_boot_external,
      bootstrap_resamples_successful = length(external_results),
      stringsAsFactors = FALSE
    )
  }))
}))

external_incremental <- bind_rows(lapply(incremental_names, function(metric_name) {
  draws <- external_incremental_matrix[, metric_name]
  data.frame(
    landmark = "L24",
    comparison = "M24-L24 minus M12-L24",
    metric = metric_name,
    estimate = external_point_incremental[metric_name],
    lower_95CI = quantile_safe(draws, 0.025),
    upper_95CI = quantile_safe(draws, 0.975),
    interpretation = "Positive values favor M24-L24",
    validation = "eICU-CRD external validation with cohort-level MICE excluding the outcome",
    bootstrap = "Paired hospital-cluster bootstrap with outcome-excluded MICE repeated within each resample",
    bootstrap_resamples_requested = n_boot_external,
    bootstrap_resamples_successful = length(external_results),
    stringsAsFactors = FALSE
  )
}))

write.csv(external_performance, file.path(tables_dir, "primary_external_performance_L24.csv"), row.names = FALSE)
write.csv(external_incremental, file.path(tables_dir, "primary_external_incremental_L24.csv"), row.names = FALSE)

# Secondary paired DeLong test for the eICU external AUC comparison only.
# This test is nominal, is not adjusted for multiplicity, and does not account
# for hospital clustering. Primary inference remains based on the paired
# hospital-cluster bootstrap difference and its 95% confidence interval.
external_roc_earlier <- pROC::roc(
  response = y_eicu,
  predictor = pred_eicu_point$M12_L24,
  quiet = TRUE,
  direction = "<"
)
external_roc_later <- pROC::roc(
  response = y_eicu,
  predictor = pred_eicu_point$M24_L24,
  quiet = TRUE,
  direction = "<"
)
external_delong_test <- tryCatch(
  pROC::roc.test(
    external_roc_later,
    external_roc_earlier,
    paired = TRUE,
    method = "delong"
  ),
  error = function(e) NULL
)

external_delong_table <- data.frame(
  landmark = "L24",
  dataset = "eICU-CRD external validation",
  comparison = "M24-L24 minus M12-L24",
  auc_earlier = as.numeric(pROC::auc(external_roc_earlier)),
  auc_later = as.numeric(pROC::auc(external_roc_later)),
  delta_auc = as.numeric(
    pROC::auc(external_roc_later) - pROC::auc(external_roc_earlier)
  ),
  paired_delong_p = if (is.null(external_delong_test)) {
    NA_real_
  } else {
    as.numeric(external_delong_test$p.value)
  },
  role = "Secondary supplementary analysis",
  multiplicity = "Nominal P value; not adjusted for multiplicity",
  clustering = "Paired DeLong test does not account for hospital clustering",
  primary_inference = paste0(
    "Use the paired hospital-cluster bootstrap Delta AUC and 95% CI from ",
    "primary_external_incremental_L24.csv"
  ),
  stringsAsFactors = FALSE
)

write.csv(
  external_delong_table,
  file.path(supplementary_dir, "SUPPLEMENTARY_eICU_paired_DeLong_L24.csv"),
  row.names = FALSE
)

saveRDS(
  list(
    metric_draws = external_metric_array,
    incremental_draws = external_incremental_matrix,
    calibration_draws = external_calibration_array
  ),
  file.path(audit_dir, "primary_external_bootstrap_draws_L24.rds")
)

# Calibration curves are displayed only across the central prediction support
# of each dataset/model to avoid unstable spline extrapolation.
calibration_support <- list(
  MIMIC_IV = lapply(pred_mimic_apparent, function(p) {
    as.numeric(stats::quantile(p, probs = c(0.01, 0.99), na.rm = TRUE, names = FALSE))
  }),
  eICU_CRD = lapply(pred_eicu_point, function(p) {
    as.numeric(stats::quantile(p, probs = c(0.01, 0.99), na.rm = TRUE, names = FALSE))
  })
)

mask_to_support <- function(values, grid, support) {
  out <- values
  out[grid < support[1] | grid > support[2]] <- NA_real_
  out
}

# -----------------------------
# 14. Export redrawable primary-analysis figure data
# -----------------------------
roc_plot_data <- bind_rows(
  bind_rows(lapply(model_names, function(model_name) {
    data.frame(
      dataset = "MIMIC-IV",
      validation = "Internal validation",
      curve_type = "Bootstrap optimism-corrected",
      landmark = "L24",
      model = model_name,
      model_label = unname(model_labels[model_name]),
      fpr = roc_fpr_grid,
      tpr = corrected_roc[[model_name]],
      stringsAsFactors = FALSE
    )
  })),
  bind_rows(lapply(model_names, function(model_name) {
    data.frame(
      dataset = "eICU-CRD",
      validation = "External validation",
      curve_type = "External point estimate",
      landmark = "L24",
      model = model_name,
      model_label = unname(model_labels[model_name]),
      fpr = roc_fpr_grid,
      tpr = external_point_curves$roc[[model_name]],
      stringsAsFactors = FALSE
    )
  }))
)
write.csv(roc_plot_data, file.path(plot_data_dir, "ROC_curve_data_L24.csv"), row.names = FALSE)

auc_annotation <- bind_rows(
  internal_corrected_performance %>%
    filter(metric == "AUC") %>%
    transmute(
      dataset = "MIMIC-IV",
      validation = "Internal validation",
      curve_type = "Bootstrap optimism-corrected",
      landmark,
      model,
      model_label,
      estimate,
      lower_95CI = NA_real_,
      upper_95CI = NA_real_
    ),
  external_performance %>%
    filter(metric == "AUC") %>%
    transmute(
      dataset = "eICU-CRD",
      validation = "External validation",
      curve_type = "External point estimate",
      landmark,
      model,
      model_label,
      estimate,
      lower_95CI,
      upper_95CI
    )
)
write.csv(auc_annotation, file.path(plot_data_dir, "ROC_AUC_annotations_L24.csv"), row.names = FALSE)

calibration_plot_data <- bind_rows(
  bind_rows(lapply(model_names, function(model_name) {
    data.frame(
      dataset = "MIMIC-IV",
      validation = "Internal validation",
      curve_type = "Bootstrap optimism-corrected",
      landmark = "L24",
      model = model_name,
      model_label = unname(model_labels[model_name]),
      predicted_risk = calibration_risk_grid,
      observed_risk = mask_to_support(
        corrected_calibration[[model_name]],
        calibration_risk_grid,
        calibration_support$MIMIC_IV[[model_name]]
      ),
      lower_95CI = NA_real_,
      upper_95CI = NA_real_,
      stringsAsFactors = FALSE
    )
  })),
  bind_rows(lapply(model_names, function(model_name) {
    lower <- apply(
      external_calibration_array[, model_name, , drop = FALSE],
      3,
      quantile_safe,
      p = 0.025
    )
    upper <- apply(
      external_calibration_array[, model_name, , drop = FALSE],
      3,
      quantile_safe,
      p = 0.975
    )
    data.frame(
      dataset = "eICU-CRD",
      validation = "External validation",
      curve_type = "External point estimate",
      landmark = "L24",
      model = model_name,
      model_label = unname(model_labels[model_name]),
      predicted_risk = calibration_risk_grid,
      observed_risk = mask_to_support(
        external_point_curves$calibration[[model_name]],
        calibration_risk_grid,
        calibration_support$eICU_CRD[[model_name]]
      ),
      lower_95CI = mask_to_support(
        lower,
        calibration_risk_grid,
        calibration_support$eICU_CRD[[model_name]]
      ),
      upper_95CI = mask_to_support(
        upper,
        calibration_risk_grid,
        calibration_support$eICU_CRD[[model_name]]
      ),
      stringsAsFactors = FALSE
    )
  }))
)
write.csv(calibration_plot_data, file.path(plot_data_dir, "Calibration_curve_data_L24.csv"), row.names = FALSE)

calibration_annotation_metrics <- c("Calibration_intercept", "Calibration_slope", "O_E_ratio")
calibration_annotations <- bind_rows(
  internal_corrected_performance %>%
    filter(metric %in% calibration_annotation_metrics) %>%
    transmute(
      dataset = "MIMIC-IV",
      validation = "Internal validation",
      curve_type = "Bootstrap optimism-corrected",
      landmark,
      model,
      model_label,
      metric,
      estimate,
      lower_95CI = NA_real_,
      upper_95CI = NA_real_
    ),
  external_performance %>%
    filter(metric %in% calibration_annotation_metrics) %>%
    transmute(
      dataset = "eICU-CRD",
      validation = "External validation",
      curve_type = "External point estimate",
      landmark,
      model,
      model_label,
      metric,
      estimate,
      lower_95CI,
      upper_95CI
    )
)
write.csv(calibration_annotations, file.path(plot_data_dir, "Calibration_annotations_L24.csv"), row.names = FALSE)

# Save distributions for optional rugs/histograms without rerunning models.
risk_distribution_data <- bind_rows(
  data.frame(
    dataset = "MIMIC-IV",
    validation = "Internal validation",
    landmark = "L24",
    model = "M12_L24",
    outcome = y_mimic,
    predicted_risk = pred_mimic_apparent$M12_L24,
    note = "Patient-level apparent risks retained only to display the prediction distribution; calibration and performance curves are optimism-corrected."
  ),
  data.frame(
    dataset = "MIMIC-IV",
    validation = "Internal validation",
    landmark = "L24",
    model = "M24_L24",
    outcome = y_mimic,
    predicted_risk = pred_mimic_apparent$M24_L24,
    note = "Patient-level apparent risks retained only to display the prediction distribution; calibration and performance curves are optimism-corrected."
  ),
  data.frame(
    dataset = "eICU-CRD",
    validation = "External validation",
    landmark = "L24",
    model = "M12_L24",
    outcome = y_eicu,
    predicted_risk = pred_eicu_point$M12_L24,
    note = "External patient-level point predictions."
  ),
  data.frame(
    dataset = "eICU-CRD",
    validation = "External validation",
    landmark = "L24",
    model = "M24_L24",
    outcome = y_eicu,
    predicted_risk = pred_eicu_point$M24_L24,
    note = "External patient-level point predictions."
  )
)
write.csv(risk_distribution_data, file.path(plot_data_dir, "Prediction_risk_distribution_L24.csv"), row.names = FALSE)

# -----------------------------
# 15. Deployment-style frozen deterministic pipeline
# -----------------------------
mode01 <- function(x) {
  z <- safe_numeric(x)
  z <- z[!is.na(z)]
  if (length(z) == 0L) return(0)
  tab <- table(z)
  as.numeric(names(tab)[which.max(tab)])
}

build_deterministic_preprocessor <- function(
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

apply_deterministic_preprocessor <- function(df, preprocessor) {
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

fit_frozen_deployment_model <- function(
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

predict_frozen_deployment_model <- function(pipeline, new_df) {
  transformed <- apply_deterministic_preprocessor(new_df, pipeline$preprocessor)
  predict_ridge_complete(pipeline$fit, transformed)
}

# Indicator definitions are fixed from the full MIMIC development risk set.
deployment_indicator_vars <- lapply(model_specs, function(predictors) {
  predictors[vapply(
    predictors,
    function(v) any(numeric_missing(mimic_24h[[v]])),
    logical(1)
  )]
})

frozen_pipelines <- lapply(names(model_specs), function(model_name) {
  fit_frozen_deployment_model(
    development_df = mimic_24h,
    predictors = model_specs[[model_name]],
    outcome = outcome_var,
    foldid = foldid_full,
    indicator_vars = deployment_indicator_vars[[model_name]],
    lambda_choice = lambda_choice
  )
})
names(frozen_pipelines) <- names(model_specs)

saveRDS(frozen_pipelines, file.path(models_dir, "deployment_frozen_pipelines_L24.rds"))

# Export the complete frozen deterministic rules.
deployment_preprocessing_audit <- bind_rows(lapply(names(frozen_pipelines), function(model_name) {
  pipe <- frozen_pipelines[[model_name]]
  pp <- pipe$preprocessor
  feature_table <- data.frame(
    model = model_name,
    source_predictor = pp$predictors,
    deterministic_fill_value = as.numeric(pp$fill_values[pp$predictors]),
    fill_type = ifelse(pp$predictors %in% binary_predictors, "MIMIC mode", "MIMIC median"),
    missingness_indicator_in_model = pp$predictors %in% pp$indicator_vars,
    stringsAsFactors = FALSE
  )
  feature_table
}))
write.csv(
  deployment_preprocessing_audit,
  file.path(audit_dir, "deployment_frozen_imputation_rules_L24.csv"),
  row.names = FALSE
)

write.csv(
  bind_rows(lapply(names(frozen_pipelines), function(model_name) {
    pipe <- frozen_pipelines[[model_name]]
    data.frame(
      model = model_name,
      feature = names(pipe$fit$center),
      center = as.numeric(pipe$fit$center),
      scale = as.numeric(pipe$fit$scale),
      lambda = pipe$fit$selected_lambda,
      stringsAsFactors = FALSE
    )
  })),
  file.path(audit_dir, "deployment_frozen_standardization_lambda_L24.csv"),
  row.names = FALSE
)

write.csv(
  bind_rows(lapply(names(frozen_pipelines), function(model_name) {
    pipe <- frozen_pipelines[[model_name]]
    coef_mat <- as.matrix(coef(pipe$fit$cvfit, s = pipe$fit$selected_lambda))
    data.frame(
      model = model_name,
      feature = rownames(coef_mat),
      coefficient_on_standardized_scale = as.numeric(coef_mat[, 1]),
      lambda = pipe$fit$selected_lambda,
      stringsAsFactors = FALSE
    )
  })),
  file.path(audit_dir, "deployment_frozen_coefficients_L24.csv"),
  row.names = FALSE
)

pred_deploy_mimic_apparent <- lapply(names(frozen_pipelines), function(model_name) {
  predict_frozen_deployment_model(frozen_pipelines[[model_name]], mimic_24h)
})
names(pred_deploy_mimic_apparent) <- names(frozen_pipelines)

pred_deploy_eicu <- lapply(names(frozen_pipelines), function(model_name) {
  predict_frozen_deployment_model(frozen_pipelines[[model_name]], eicu_24h)
})
names(pred_deploy_eicu) <- names(frozen_pipelines)

deploy_apparent_metrics <- metrics_from_prediction_list(y_mimic, pred_deploy_mimic_apparent)
deploy_external_point_metrics <- metrics_from_prediction_list(y_eicu, pred_deploy_eicu)
deploy_apparent_incremental <- calc_incremental_metrics(deploy_apparent_metrics)
deploy_external_point_incremental <- calc_incremental_metrics(deploy_external_point_metrics)

# Internal bootstrap for the complete deterministic development pipeline.
deployment_internal_one <- function(iteration) {
  tryCatch({
    set.seed(seed_main + 600000L + iteration)
    n <- nrow(mimic_24h)
    idx <- sample(seq_len(n), n, replace = TRUE)
    boot_data <- mimic_24h[idx, , drop = FALSE]
    y_boot <- as.integer(boot_data[[outcome_var]])
    if (length(unique(y_boot)) < 2L) stop("One outcome class.")

    foldid_boot <- make_grouped_stratified_foldid(
      y_boot,
      group = idx,
      k = nfolds_bootstrap,
      seed = seed_main + 610000L + iteration
    )

    boot_pipelines <- lapply(names(model_specs), function(model_name) {
      fit_frozen_deployment_model(
        development_df = boot_data,
        predictors = model_specs[[model_name]],
        outcome = outcome_var,
        foldid = foldid_boot,
        indicator_vars = deployment_indicator_vars[[model_name]],
        lambda_choice = lambda_choice
      )
    })
    names(boot_pipelines) <- names(model_specs)

    pred_train <- lapply(names(model_specs), function(model_name) {
      predict_frozen_deployment_model(boot_pipelines[[model_name]], boot_data)
    })
    names(pred_train) <- names(model_specs)

    pred_test <- lapply(names(model_specs), function(model_name) {
      predict_frozen_deployment_model(boot_pipelines[[model_name]], mimic_24h)
    })
    names(pred_test) <- names(model_specs)

    metric_train <- metrics_from_prediction_list(y_boot, pred_train)
    metric_test <- metrics_from_prediction_list(y_mimic, pred_test)

    list(
      ok = TRUE,
      iteration = iteration,
      metric_train = metric_train,
      metric_test = metric_test,
      incremental_train = calc_incremental_metrics(metric_train),
      incremental_test = calc_incremental_metrics(metric_test)
    )
  }, error = function(e) {
    list(ok = FALSE, iteration = iteration, error = conditionMessage(e))
  })
}

deploy_internal_checkpoint <- file.path(checkpoint_dir, "deployment_internal_bootstrap_L24.rds")
deploy_internal_all <- run_checkpointed_batches(
  seq_len(n_boot_deployment_internal),
  deployment_internal_one,
  deploy_internal_checkpoint,
  batch_size = max(10L, batch_size_internal),
  use_parallel = use_parallel,
  label = "Deployment internal bootstrap"
)

deploy_internal_ok <- vapply(deploy_internal_all, function(x) isTRUE(x$ok), logical(1))
if (sum(deploy_internal_ok) < 0.95 * n_boot_deployment_internal) {
  stop("Fewer than 95% of deployment internal bootstrap iterations succeeded.")
}
deploy_internal_results <- deploy_internal_all[deploy_internal_ok]

deploy_metric_optimism <- array(
  NA_real_,
  dim = c(length(deploy_internal_results), length(model_names), length(metric_names)),
  dimnames = list(NULL, model_names, metric_names)
)
deploy_incremental_optimism <- matrix(
  NA_real_,
  nrow = length(deploy_internal_results),
  ncol = length(incremental_names),
  dimnames = list(NULL, incremental_names)
)

for (i in seq_along(deploy_internal_results)) {
  res <- deploy_internal_results[[i]]
  deploy_metric_optimism[i, , ] <- res$metric_train - res$metric_test
  deploy_incremental_optimism[i, ] <- res$incremental_train - res$incremental_test
}

deploy_corrected_metrics <- deploy_apparent_metrics - apply(deploy_metric_optimism, c(2, 3), mean, na.rm = TRUE)
deploy_corrected_incremental <- deploy_apparent_incremental - colMeans(deploy_incremental_optimism, na.rm = TRUE)

# External cluster bootstrap for fixed deployment predictions.
deployment_external_one <- function(iteration) {
  tryCatch({
    clusters <- as.character(eicu_24h$hospitalid)
    unique_clusters <- unique(clusters)
    set.seed(seed_main + 700000L + iteration)
    sampled_clusters <- sample(unique_clusters, length(unique_clusters), replace = TRUE)
    idx <- unlist(lapply(sampled_clusters, function(cl) which(clusters == cl)), use.names = FALSE)
    y_boot <- y_eicu[idx]
    if (length(unique(y_boot)) < 2L) stop("One outcome class.")

    pred_boot <- lapply(pred_deploy_eicu, function(p) p[idx])
    metric <- metrics_from_prediction_list(y_boot, pred_boot)

    list(
      ok = TRUE,
      iteration = iteration,
      metric = metric,
      incremental = calc_incremental_metrics(metric)
    )
  }, error = function(e) {
    list(ok = FALSE, iteration = iteration, error = conditionMessage(e))
  })
}

deploy_external_checkpoint <- file.path(checkpoint_dir, "deployment_external_cluster_bootstrap_L24.rds")
deploy_external_all <- run_checkpointed_batches(
  seq_len(n_boot_deployment_external),
  deployment_external_one,
  deploy_external_checkpoint,
  batch_size = 50L,
  use_parallel = use_parallel,
  label = "Deployment external cluster bootstrap"
)

deploy_external_ok <- vapply(deploy_external_all, function(x) isTRUE(x$ok), logical(1))
if (sum(deploy_external_ok) < 0.95 * n_boot_deployment_external) {
  stop("Fewer than 95% of deployment external bootstrap iterations succeeded.")
}
deploy_external_results <- deploy_external_all[deploy_external_ok]

deploy_external_metric_array <- array(
  NA_real_,
  dim = c(length(deploy_external_results), length(model_names), length(metric_names)),
  dimnames = list(NULL, model_names, metric_names)
)
deploy_external_incremental_matrix <- matrix(
  NA_real_,
  nrow = length(deploy_external_results),
  ncol = length(incremental_names),
  dimnames = list(NULL, incremental_names)
)

for (i in seq_along(deploy_external_results)) {
  deploy_external_metric_array[i, , ] <- deploy_external_results[[i]]$metric
  deploy_external_incremental_matrix[i, ] <- deploy_external_results[[i]]$incremental
}

deployment_internal_table <- bind_rows(lapply(model_names, function(model_name) {
  data.frame(
    analysis = "Deployment-style frozen deterministic pipeline",
    dataset = "MIMIC-IV",
    validation = "Bootstrap optimism-corrected internal validation",
    landmark = "L24",
    model = model_name,
    metric = metric_names,
    estimate = as.numeric(deploy_corrected_metrics[model_name, metric_names]),
    lower_95CI = NA_real_,
    upper_95CI = NA_real_,
    stringsAsFactors = FALSE
  )
}))

deployment_external_table <- bind_rows(lapply(model_names, function(model_name) {
  bind_rows(lapply(metric_names, function(metric_name) {
    draws <- deploy_external_metric_array[, model_name, metric_name]
    data.frame(
      analysis = "Deployment-style frozen deterministic pipeline",
      dataset = "eICU-CRD",
      validation = "External validation",
      landmark = "L24",
      model = model_name,
      metric = metric_name,
      estimate = deploy_external_point_metrics[model_name, metric_name],
      lower_95CI = quantile_safe(draws, 0.025),
      upper_95CI = quantile_safe(draws, 0.975),
      stringsAsFactors = FALSE
    )
  }))
}))

deployment_incremental_table <- bind_rows(
  data.frame(
    analysis = "Deployment-style frozen deterministic pipeline",
    dataset = "MIMIC-IV",
    validation = "Bootstrap optimism-corrected internal validation",
    landmark = "L24",
    comparison = "M24-L24 minus M12-L24",
    metric = names(deploy_corrected_incremental),
    estimate = as.numeric(deploy_corrected_incremental),
    lower_95CI = NA_real_,
    upper_95CI = NA_real_,
    stringsAsFactors = FALSE
  ),
  bind_rows(lapply(incremental_names, function(metric_name) {
    draws <- deploy_external_incremental_matrix[, metric_name]
    data.frame(
      analysis = "Deployment-style frozen deterministic pipeline",
      dataset = "eICU-CRD",
      validation = "External validation",
      landmark = "L24",
      comparison = "M24-L24 minus M12-L24",
      metric = metric_name,
      estimate = deploy_external_point_incremental[metric_name],
      lower_95CI = quantile_safe(draws, 0.025),
      upper_95CI = quantile_safe(draws, 0.975),
      stringsAsFactors = FALSE
    )
  }))
)

write.csv(
  bind_rows(deployment_internal_table, deployment_external_table),
  file.path(tables_dir, "deployment_frozen_pipeline_performance_L24.csv"),
  row.names = FALSE
)
write.csv(
  deployment_incremental_table,
  file.path(tables_dir, "deployment_frozen_pipeline_incremental_L24.csv"),
  row.names = FALSE
)

# Direct comparison of the two missing-data strategies in eICU.
missing_data_strategy_comparison <- bind_rows(
  external_performance %>%
    transmute(
      missing_data_strategy = "Primary retrospective validation using cohort-level MICE",
      model,
      metric,
      estimate,
      lower_95CI,
      upper_95CI
    ),
  deployment_external_table %>%
    transmute(
      missing_data_strategy = "Deployment-style validation using a fully frozen deterministic pipeline",
      model,
      metric,
      estimate,
      lower_95CI,
      upper_95CI
    )
)
write.csv(
  missing_data_strategy_comparison,
  file.path(tables_dir, "external_missing_data_strategy_comparison_L24.csv"),
  row.names = FALSE
)

# -----------------------------
# 16. Manuscript-facing combined tables
# -----------------------------
primary_performance_combined <- bind_rows(
  internal_corrected_performance %>%
    transmute(
      analysis = "Primary cohort-level MICE analysis",
      dataset = "MIMIC-IV",
      validation,
      landmark,
      model,
      model_label,
      metric,
      estimate,
      lower_95CI = NA_real_,
      upper_95CI = NA_real_
    ),
  external_performance %>%
    transmute(
      analysis = "Primary cohort-level MICE analysis",
      dataset = "eICU-CRD",
      validation,
      landmark,
      model,
      model_label,
      metric,
      estimate,
      lower_95CI,
      upper_95CI
    )
)
write.csv(
  primary_performance_combined,
  file.path(tables_dir, paste0(manuscript_prefix, "_primary_performance_L24.csv")),
  row.names = FALSE
)

primary_incremental_combined <- bind_rows(
  internal_corrected_incremental %>%
    transmute(
      analysis = "Primary cohort-level MICE analysis",
      dataset = "MIMIC-IV",
      validation,
      landmark,
      comparison,
      metric,
      estimate,
      lower_95CI = NA_real_,
      upper_95CI = NA_real_,
      interpretation
    ),
  external_incremental %>%
    transmute(
      analysis = "Primary cohort-level MICE analysis",
      dataset = "eICU-CRD",
      validation,
      landmark,
      comparison,
      metric,
      estimate,
      lower_95CI,
      upper_95CI,
      interpretation
    )
)
write.csv(
  primary_incremental_combined,
  file.path(tables_dir, paste0(manuscript_prefix, "_primary_incremental_L24.csv")),
  row.names = FALSE
)

# -----------------------------
# 17. Revision-specific reporting: exact individual-model parameters and
#     verified probability reconstruction (not an averaged regression equation).
# -----------------------------
parameters <- bind_rows(lapply(model_names,function(nm) {
  bind_rows(lapply(seq_along(locked_mi_models[[nm]]$fits),function(i) {
    fit <- locked_mi_models[[nm]]$fits[[i]]
    features <- fit$predictors
    co <- as.matrix(coef(fit$cvfit,s=fit$selected_lambda))
    stopifnot(identical(rownames(co),c("(Intercept)",features)),
              identical(names(fit$center),features),identical(names(fit$scale),features),
              all(is.finite(co)),all(is.finite(fit$center)),all(is.finite(fit$scale)),
              all(fit$scale>0),is.finite(fit$selected_lambda),fit$selected_lambda>0,
              fit$training_n==expected_mimic_n,fit$training_events==expected_mimic_events)
    beta <- as.numeric(co[features,1])/as.numeric(fit$scale[features])
    raw_intercept <- as.numeric(co[1,1])-sum(beta*fit$center[features])
    data.frame(model=nm,development_imputation=i,feature=c("(Intercept)",features),
      standardized_coefficient=as.numeric(co[,1]),
      center=c(NA_real_,as.numeric(fit$center[features])),
      scale=c(NA_real_,as.numeric(fit$scale[features])),
      original_unit_coefficient=c(raw_intercept,beta),
      lambda=fit$selected_lambda,lambda_min=fit$cvfit$lambda.min,
      lambda_1se=fit$cvfit$lambda.1se,alpha=0,training_n=fit$training_n,
      training_events=fit$training_events,stringsAsFactors=FALSE)
  }))
}))
stopifnot(nrow(parameters)==2L*mice_m*11L,
          !anyDuplicated(parameters[c("model","development_imputation","feature")]),
          length(foldid_full)==expected_mimic_n,length(unique(foldid_full))==nfolds_final,
          all(vapply(locked_mi_models,function(x)length(x$fits)==mice_m,logical(1))))
coef_summary <- parameters %>% group_by(model,feature) %>% summarise(
  n_models=n(),mean_standardized=mean(standardized_coefficient),
  sd_standardized=sd(standardized_coefficient),median_standardized=median(standardized_coefficient),
  q1_standardized=quantile(standardized_coefficient,.25),q3_standardized=quantile(standardized_coefficient,.75),
  min_standardized=min(standardized_coefficient),max_standardized=max(standardized_coefficient),
  mean_original_unit=mean(original_unit_coefficient),
  note="Descriptive across imputed fits; not a pooled prediction equation or causal importance",.groups="drop")
lambda_table <- parameters %>% filter(feature=="(Intercept)") %>%
  select(model,development_imputation,lambda,lambda_min,lambda_1se,alpha,training_n,training_events)
fold_table <- as.data.frame(table(fold=foldid_full,outcome=y_mimic),stringsAsFactors=FALSE)
# Verify every constituent probability, not merely an aggregate coefficient.
manual_predict <- function(param,new_df) {
  stopifnot(sum(param$feature=="(Intercept)")==1L)
  a <- param$original_unit_coefficient[param$feature=="(Intercept)"]
  b <- param[param$feature!="(Intercept)",,drop=FALSE]
  x <- make_numeric_matrix(new_df,b$feature,"manual coefficient verification")
  clip_prob(plogis(as.numeric(a+x%*%b$original_unit_coefficient)))
}
ensemble_qc <- bind_rows(lapply(c("MIMIC-IV","eICU-CRD"),function(db) {
  completed_sets <- if(db=="MIMIC-IV") mimic_completed_by_model else eicu_completed_by_model
  target <- if(db=="MIMIC-IV") pred_mimic_apparent else pred_eicu_point
  bind_rows(lapply(model_names,function(nm) {
    data_list <- completed_sets[[nm]]; fit_list <- locked_mi_models[[nm]]$fits
    stopifnot(length(data_list)==mice_m,length(fit_list)==mice_m)
    manual_columns <- vector("list",length(data_list)*length(fit_list)); j <- 0L
    max_component_difference <- 0
    for(i in seq_along(fit_list)) {
      param <- parameters[parameters$model==nm & parameters$development_imputation==i,,drop=FALSE]
      for(d in data_list) {
        j <- j+1L
        q <- manual_predict(param,d)
        p <- predict_ridge_complete(fit_list[[i]],d)
        max_component_difference <- max(max_component_difference,abs(p-q))
        manual_columns[[j]] <- q
      }
    }
    rebuilt <- clip_prob(rowMeans(do.call(cbind,manual_columns)))
    diff <- max(abs(rebuilt-target[[nm]]))
    stopifnot(all(is.finite(rebuilt)),j==mice_m^2,max_component_difference<1e-9,diff<1e-9)
    data.frame(dataset=db,model=nm,patients=length(rebuilt),fitted_models=length(fit_list),
      imputed_prediction_datasets=length(data_list),probabilities_per_patient=j,
      max_single_probability_difference=max_component_difference,max_ensemble_difference=diff,
      min_risk=min(rebuilt),max_risk=max(rebuilt),mean_risk=mean(rebuilt),status="PASS")
  }))
}))
write.csv(parameters,file.path(models_dir,"R2_complete_model_parameters.csv"),row.names=FALSE)
write.csv(coef_summary,file.path(tables_dir,"R2_standardized_coefficient_summary.csv"),row.names=FALSE)

# Four full-cohort MI specifications: actual and requested predictor matrices,
# actual methods, logged events, missingness and completion verification.
mi_qc <- list(); mi_method_rows <- list(); mi_matrix_rows <- list(); mi_event_rows <- list()
for(db in c("MIMIC-IV","eICU-CRD")) {
  full_mi <- if(db=="MIMIC-IV") mimic_mi else eicu_mi
  for(nm in model_names) {
    obj <- full_mi[[nm]]; pm <- obj$mids$predictorMatrix
    orig <- obj$mids$data
    check_mi_completed(orig,obj$mids,obj$completed,model_specs[[nm]],outcome_var,FALSE,paste(db,nm))
    mi_qc[[length(mi_qc)+1L]] <- data.frame(dataset=db,model=nm,n=nrow(orig),
      m=obj$mids$m,maxit=obj$mids$iteration,missing_before=sum(is.na(orig)),
      missing_after=sum(vapply(obj$completed,function(d)sum(is.na(d)),numeric(1))),
      outcome_predictor_nonzero=sum(pm[,outcome_var]!=0),outcome_imputed=obj$mids$method[[outcome_var]]!="",
      logged_events=if(is.null(obj$logged_events))0L else nrow(obj$logged_events),
      observed_values_unchanged=TRUE,status="PASS")
    mi_method_rows[[length(mi_method_rows)+1L]] <- data.frame(dataset=db,model=nm,
      variable=names(orig),missing_n=vapply(orig,function(z)sum(is.na(z)),numeric(1)),
      requested_method=unname(obj$method[names(orig)]),actual_method=unname(obj$mids$method[names(orig)]))
    a <- as.data.frame(as.table(pm),stringsAsFactors=FALSE)
    names(a) <- c("target","predictor","actual")
    a$requested <- obj$predictor_matrix[cbind(match(a$target,rownames(obj$predictor_matrix)),
                                               match(a$predictor,colnames(obj$predictor_matrix)))]
    mi_matrix_rows[[length(mi_matrix_rows)+1L]] <- cbind(dataset=db,model=nm,a)
    if(!is.null(obj$logged_events) && nrow(obj$logged_events)>0L) {
      mi_event_rows[[length(mi_event_rows)+1L]] <- cbind(dataset=db,model=nm,obj$logged_events)
    }
  }
}
mi_qc <- bind_rows(mi_qc); mi_methods <- bind_rows(mi_method_rows); mi_matrices <- bind_rows(mi_matrix_rows)
mi_events <- if(length(mi_event_rows)) bind_rows(mi_event_rows) else data.frame(note="No logged full-cohort MICE events")

# Original success threshold (>=95%) is kept, but incomplete runs are REVIEW,
# never silent PASS. Count valid draws per reported metric separately.
boot_status <- bind_rows(lapply(list(
  list(label="Primary internal",items=internal_results_all,requested=n_boot_internal),
  list(label="Primary external cluster",items=external_results_all,requested=n_boot_external),
  list(label="Frozen pipeline internal",items=deploy_internal_all,requested=n_boot_deployment_internal),
  list(label="Frozen pipeline external cluster",items=deploy_external_all,requested=n_boot_deployment_external)),function(a) {
    ok <- vapply(a$items,function(x)isTRUE(x$ok),logical(1))
    data.frame(analysis=a$label,requested=a$requested,successful=sum(ok),failed=a$requested-sum(ok),
      success_rate=sum(ok)/a$requested,status=if(sum(ok)==a$requested)"PASS" else "REVIEW")
  }))
# Retain explicit family labels for failed iterations.
failed_draws <- bind_rows(lapply(c("primary_internal","primary_external","deployment_internal","deployment_external"),function(nm) {
  a <- switch(nm,primary_internal=internal_results_all,primary_external=external_results_all,
    deployment_internal=deploy_internal_all,deployment_external=deploy_external_all)
  bad <- a[!vapply(a,function(x)isTRUE(x$ok),logical(1))]
  if(!length(bad))return(NULL)
  bind_rows(lapply(bad,function(x)data.frame(analysis=nm,iteration=if(is.null(x$iteration))NA_integer_ else x$iteration,
    error=if(is.null(x$error))"Missing result" else x$error)))
}))
if(!nrow(failed_draws))failed_draws <- data.frame(analysis="None",iteration=NA_integer_,error="All requested draws succeeded")
finite_metric_counts <- function(a,label,requested) {
  z <- apply(is.finite(a),c(2,3),sum)
  d <- as.data.frame(as.table(z),stringsAsFactors=FALSE);names(d)<-c("model","metric","finite_draws")
  d$analysis <- label;d$requested <- requested;d$status <- ifelse(d$finite_draws==requested,"PASS","REVIEW");d
}
metric_draw_qc <- bind_rows(finite_metric_counts(metric_optimism_array,"Primary internal",n_boot_internal),
  finite_metric_counts(external_metric_array,"Primary external",n_boot_external),
  finite_metric_counts(deploy_metric_optimism,"Frozen internal",n_boot_deployment_internal),
  finite_metric_counts(deploy_external_metric_array,"Frozen external",n_boot_deployment_external))

# Submitted manuscript Table 2 and Supplementary Table S5: historical rounded
# values are audit targets, never substituted for recomputed estimates.
historical <- data.frame(dataset=rep(c("MIMIC-IV","eICU-CRD"),each=14),
 model=rep(rep(c("M12_L24","M24_L24"),each=7),2),
 metric=rep(c("AUC","AUPRC","Brier","Scaled_Brier","O_E_ratio","Calibration_intercept","Calibration_slope"),4),
 historical_estimate=c(.815,.541,.125,.219,1.004,.003,1.066,
                        .850,.595,.117,.265,1.007,.008,1.104,
                        .728,.291,.096,.079,.872,-.180,.836,
                        .766,.357,.090,.132,.915,-.116,1.005),
 historical_lower=c(rep(NA_real_,14),.688,.222,.085,.020,.737,-.390,.686,
                                     .725,.274,.079,.070,.781,-.317,.822),
 # Latest revised Table 2 uses 0.099: archived unrounded Brier upper CI
 # 0.0994711377777581 rounds to 0.099, not the older reference 0.100.
 # This updates only a reporting/QC target; estimates and tolerance are unchanged.
 historical_upper=c(rep(NA_real_,14),.766,.371,.106,.133,1.021,.028,.989,
                                     .803,.454,.099,.190,1.064,.082,1.213),
 displayed_digits=3L,stringsAsFactors=FALSE)
replication <- left_join(historical,primary_performance_combined %>%
  select(dataset,model,metric,estimate,lower_95CI,upper_95CI),by=c("dataset","model","metric"))
stopifnot(nrow(replication)==28L,all(is.finite(replication$estimate)))
replication$point_difference <- replication$estimate-replication$historical_estimate
replication$lower_difference <- replication$lower_95CI-replication$historical_lower
replication$upper_difference <- replication$upper_95CI-replication$historical_upper
replication$point_rounding_match <- abs(replication$point_difference)<=.0005+1e-10
replication$CI_rounding_match <- ifelse(is.na(replication$historical_lower),NA,
  is.finite(replication$lower_difference)&is.finite(replication$upper_difference)&
    abs(replication$lower_difference)<=.0005+1e-10&abs(replication$upper_difference)<=.0005+1e-10)
replication$status <- ifelse(replication$point_rounding_match &
  (is.na(replication$CI_rounding_match)|replication$CI_rounding_match),"PASS","REVIEW")
# Historical paired differences from Results / Figure 3. Brier reduction is
# earlier minus later; all four positive directions favor later information.
historical_delta <- data.frame(dataset=rep(c("MIMIC-IV","eICU-CRD"),each=4),
 metric=rep(c("Delta_AUC","Delta_AUPRC","Brier_reduction","Delta_Scaled_Brier"),2),
 historical_estimate=c(.035,.055,.0075,.047,.038,.066,.0055,.052),
 historical_lower=c(rep(NA_real_,4),.014,.025,.0027,.028),
 historical_upper=c(rep(NA_real_,4),.064,.106,.0085,.080),
 displayed_digits=rep(c(3L,3L,4L,3L),2))
replication_delta <- left_join(historical_delta,primary_incremental_combined %>%
 select(dataset,metric,estimate,lower_95CI,upper_95CI),by=c("dataset","metric"))
stopifnot(nrow(replication_delta)==8L,all(is.finite(replication_delta$estimate)))
replication_delta$point_difference <- replication_delta$estimate-replication_delta$historical_estimate
replication_delta$lower_difference <- replication_delta$lower_95CI-replication_delta$historical_lower
replication_delta$upper_difference <- replication_delta$upper_95CI-replication_delta$historical_upper
replication_delta$point_rounding_match <- abs(replication_delta$point_difference)<=.5*10^(-replication_delta$displayed_digits)+1e-10
replication_delta$CI_rounding_match <- ifelse(is.na(replication_delta$historical_lower),NA,
 is.finite(replication_delta$lower_difference)&is.finite(replication_delta$upper_difference)&
 abs(replication_delta$lower_difference)<=.5*10^(-replication_delta$displayed_digits)+1e-10&
 abs(replication_delta$upper_difference)<=.5*10^(-replication_delta$displayed_digits)+1e-10)
replication_delta$status <- ifelse(replication_delta$point_rounding_match &
  (is.na(replication_delta$CI_rounding_match)|replication_delta$CI_rounding_match),"PASS","REVIEW")

# -----------------------------
# 18. Save reusable PRIVATE analysis bundle, original metric/MI engine, and
# aggregate workbook. No patient data in the aggregate workbook.
# -----------------------------
analysis_configuration <- list(version=script_version,public_release_revision=public_release_revision,
  reference_engine_md5=engine_reference_md5,mode=analysis_mode,run_signature=run_signature,
  outcome_var=outcome_var,primary_landmark=primary_landmark,model_specs=model_specs,
  seed_main=seed_main,mice_m=mice_m,mice_maxit=mice_maxit,mice_donors=mice_donors,
  methods=c(continuous=mice_continuous_method,binary=mice_binary_method),
  mice_include_outcome_in_mimic=FALSE,mice_include_outcome_in_eicu=FALSE,
  nfolds_final=nfolds_final,nfolds_bootstrap=nfolds_bootstrap,lambda_choice=lambda_choice,
  n_boot_internal=n_boot_internal,n_boot_external=n_boot_external,
  n_boot_deployment_internal=n_boot_deployment_internal,n_boot_deployment_external=n_boot_deployment_external,
  parallel_workers=parallel_workers,roc_fpr_grid=roc_fpr_grid,calibration_risk_grid=calibration_risk_grid,
  calibration_spline_df=calibration_spline_df,internal_test_imputations="Original full-cohort outcome-excluded completions",
  external_predictions="Mean of all development-imputation model x validation-imputation probabilities; original clipping",
  primary_external_recalibration=FALSE)
# Preserve frozen predictions aligned to exact R0 IDs, not row positions alone.
primary_bundle <- list(configuration=analysis_configuration,locked_mi_models=locked_mi_models,
  parameters=parameters,foldid_full=foldid_full,
  mimic_completed_by_model=mimic_completed_by_model,eicu_completed_by_model=eicu_completed_by_model,
  mimic_predictions=mimic_predictions,eicu_predictions=eicu_predictions,
  apparent_metric_matrix=apparent_metric_matrix,apparent_incremental=apparent_incremental,
  corrected_metric_matrix=corrected_metric_matrix,corrected_incremental=corrected_incremental,
  external_point_metric_matrix=external_point_metric_matrix,external_point_incremental=external_point_incremental,
  metric_optimism_array=metric_optimism_array,incremental_optimism_matrix=incremental_optimism_matrix,
  external_metric_array=external_metric_array,external_incremental_matrix=external_incremental_matrix,
  internal_success_iterations=which(internal_ok),external_success_iterations=which(external_ok),
  primary_performance=primary_performance_combined,primary_incremental=primary_incremental_combined,
  roc_plot_data=roc_plot_data,calibration_plot_data=calibration_plot_data,
  frozen_pipelines=frozen_pipelines,deploy_corrected_metrics=deploy_corrected_metrics,
  deploy_external_point_metrics=deploy_external_point_metrics,
  deploy_corrected_incremental=deploy_corrected_incremental,deploy_external_point_incremental=deploy_external_point_incremental,
  deploy_pred_mimic_apparent=pred_deploy_mimic_apparent,deploy_pred_eicu=pred_deploy_eicu,
  bootstrap_status=boot_status,replication=replication,replication_delta=replication_delta)
# Files in Models/Audit/Checkpoints and this bundle remain private research artifacts.
save_checkpoint(primary_bundle,file.path(output_dir,"R2_primary_bundle.rds"))
saveRDS(analysis_configuration,file.path(output_dir,"analysis_configuration_L24.rds"))
# A data-free sourceable copy of the original statistical engine for R3-R7.
# Source in a separate environment if overriding settings for a sensitivity.
engine_file <- file.path(output_dir,"R2_engine.R")
writeLines(c("# Sourceable R2 helpers ONLY; no data import, fitting or bootstrap on source.",
  "# Source this file, then explicitly choose the sensitivity-specific specifications.",
  "suppressPackageStartupMessages({library(dplyr); library(tidyr); library(mice); library(glmnet); library(pROC); library(PRROC)})"),engine_file)
engine_names <- c("model_specs","model_labels","binary_predictors","outcome_var","seed_main","mice_m","mice_maxit",
  "mice_donors","mice_continuous_method","mice_binary_method","lambda_choice","nfolds_final","nfolds_bootstrap",
  "roc_fpr_grid","calibration_risk_grid","calibration_spline_df","safe_numeric","numeric_missing","clip_prob",
  "check_required_columns","make_stratified_foldid","make_grouped_stratified_foldid","quantile_safe",
  "prepare_mice_data","build_mice_specification","complete_mice_as_numeric","check_mi_completed",
  "run_mice_imputation","run_model_specific_mice","make_numeric_matrix","standardize_from_training",
  "apply_standardization","fit_ridge_complete","predict_ridge_complete","fit_mi_model_set","fit_all_mi_models",
  "predict_mi_model_set","extract_mi_preprocessing_audit","extract_mi_coefficients","calc_metrics",
  "calc_incremental_metrics","roc_curve_on_grid","fit_calibration_curve","metrics_from_prediction_list",
  "curves_from_prediction_list","recover_checkpoint","save_checkpoint","run_checkpointed_batches",
  "mode01","build_deterministic_preprocessor","apply_deterministic_preprocessor","fit_frozen_deployment_model",
  "predict_frozen_deployment_model")
stopifnot(all(vapply(engine_names,exists,logical(1),envir=environment(),inherits=FALSE)))
dump(engine_names,file=engine_file,append=TRUE,envir=environment())
# Parsing does not execute the engine and catches malformed export syntax.
# In final mode, verify that the freshly exported helpers AND constants match
# the archived reference expression by expression before using that reference.
# The canonical file keeps downstream historical integrity checks portable.
generated_engine_expr <- parse(file=engine_file, keep.source=FALSE)
if (analysis_mode == "final") {
  if (!identical(generated_engine_expr, reference_engine_expr))
    stop("Generated formal engine differs from the historical reference. Inspect R/versions and code before downstream analysis.")
  if (!file.copy(engine_reference_tmp, engine_file, overwrite=TRUE) ||
      !identical(unname(as.character(tools::md5sum(engine_file))), engine_reference_md5))
    stop("Could not write the verified canonical formal engine")
}
# Smoke deliberately retains its smaller settings in its own generated engine.

runtime <- data.frame(component=c("R", "platform", "RNG", "mode", "main_seed", "MICE_m", "MICE_maxit", "MICE_donors",
 "CV_folds", "workers", "lambda_choice", "external_hospitals", packages),
 value=c(R.version.string,R.version$platform,paste(RNGkind(),collapse=" / "),analysis_mode,as.character(seed_main),
 as.character(mice_m),as.character(mice_maxit),as.character(mice_donors),as.character(nfolds_final),
 as.character(parallel_workers),lambda_choice,as.character(length(unique(eicu_24h$hospitalid))),
 vapply(packages,function(p)as.character(utils::packageVersion(p)),character(1))))
notes <- data.frame(topic=c("Risk set","Outcome","Primary predictors","MICE","Prediction ensemble","Internal validation",
 "Internal uncertainty","External validation","External uncertainty","Coefficients","Original-unit formula",
 "Calibration","Frozen sensitivity","Reproduction tolerance","Privacy","Scope"),
 detail=c("Both information cutoffs evaluated at common 24-h landmark, not a deployable 12-h model in all ICU patients.",
 "28-day post-landmark in-hospital mortality; original non-event convention unchanged; not all-cause mortality.",
 "Same 10 domains at both cutoffs; use original R0 unprefixed fields/aliases only. No added predictors in R2.",
 "Separate by cohort and cutoff. Observed outcome excluded in primary predictor matrices. PMM donors 5; logistic for incomplete binary predictors. No post-cutoff features for 12 h.",
 sprintf("For each model: %d fits x %d completed datasets = %d probabilities per patient, averaged on probability scale in both cohorts. Not average coefficients.",mice_m,mice_m,mice_m^2),
 "Bootstrap: repeat MICE in bootstrap training sample, scaling, grouped CV lambda selection and ridge fitting; evaluate on bootstrap sample and original full-cohort completions; subtract mean paired optimism. Original algorithm retained.",
 "Internal corrected values are point estimates, not an independent evaluation cohort; no internal confidence intervals manufactured from optimism draws.",
 "Use frozen MIMIC coefficients, intercepts, centering/scaling and lambda; outcome-free eICU cohort-level MI. No primary recalibration or refitting.",
 "Paired hospital-cluster bootstrap with eICU MI repeated. CI conditional on fixed development fit; does not fully propagate development uncertainty.",
 "All imputation-specific coefficients are supplied. Summary standardized coefficients are descriptive, not an equivalent ensemble or causal contributions.",
 "beta_raw = beta_std / scale; intercept_raw = intercept_std - sum(beta_std * center / scale). Clip each probability as in original, then average.",
 "Intercept from offset(logit(p)); slope from logistic regression on logit(p); O/E = sum(y)/sum(p). No intercept adjustment in primary.",
 "Original secondary deterministic median/mode and missingness-indicator sensitivity reproduced; frozen MIMIC preprocessing, not cohort-level external MI.",
 "Historical manuscript rounded values are checked within half of their last displayed digit. REVIEW indicates a difference to investigate, never forced matching.",
 "R2_RESULTS.xlsx and R2_complete_model_parameters.csv contain aggregate results/parameters. R2_primary_bundle.rds, MICE objects, checkpoints and Audit patient predictions contain patient-level data; keep local/private.",
 "R2 does not fit new severity-score, equal-window, ablation, trajectory, outcome-assisted MI, nonlinear, subgroup or recalibrated models. No DCA in R2."))
primary_metrics <- c("AUC","AUPRC","Brier","Scaled_Brier")
cal_metrics <- c("O_E_ratio","Calibration_intercept","Calibration_slope","Observed_event_rate","Mean_predicted_risk")
qc_rows <- bind_rows(data.frame(test=c("R0 dimensions and cohort locks","Original outcome and missingness","MICE actual matrices and completions",
  "Full model count and coefficients","Manual component and ensemble predictions","Shared 10-fold assignment"),
  observed=c("1009/2112; 723/1147","201/249 events; expected missingness and IMV counts",paste(nrow(mi_qc),"full cohort/cutoff MI sets"),
    paste(2*mice_m,"models;",nrow(parameters),"parameter rows"),paste(nrow(ensemble_qc),"ensembles verified"),paste(length(foldid_full),"patients")),status="PASS"),
  data.frame(test="All requested bootstrap draws succeeded",observed=paste(sum(boot_status$successful),"/",sum(boot_status$requested)),
    status=if(all(boot_status$status=="PASS"))"PASS"else"REVIEW"),
  data.frame(test="All bootstrap metric estimates finite",observed=paste(sum(metric_draw_qc$status=="PASS"),"/",nrow(metric_draw_qc)),
    status=if(all(metric_draw_qc$status=="PASS"))"PASS"else"REVIEW"),
  data.frame(test="Historical Table 2/S5 rounding match",observed=paste(sum(replication$status=="PASS"),"/",nrow(replication)),
    status=if(all(replication$status=="PASS"))"PASS"else"REVIEW"),
  data.frame(test="Historical paired differences rounding match",observed=paste(sum(replication_delta$status=="PASS"),"/",nrow(replication_delta)),
    status=if(all(replication_delta$status=="PASS"))"PASS"else"REVIEW"),
  data.frame(test="Formal analysis mode",observed=analysis_mode,status=if(analysis_mode=="final")"PASS"else"SMOKE"))
if(any(!is.finite(primary_performance_combined$estimate)))stop("Nonfinite primary performance estimate")
results_sheets <- list(QC_CHECKS=qc_rows,TABLE2_PRIMARY=filter(primary_performance_combined,metric%in%primary_metrics),
 PAIRED_DIFF=primary_incremental_combined,CALIBRATION=filter(primary_performance_combined,metric%in%cal_metrics),
 REPRODUCTION_QC=replication,REPRODUCTION_DELTA=replication_delta,BOOTSTRAP_QC=boot_status,
 METRIC_DRAW_QC=metric_draw_qc,FAILED_DRAWS=failed_draws,COHORT_QC=cohort_check,MISSINGNESS=missingness,
 RANGE_QC=range_qc,MI_QC=mi_qc,MI_METHODS=mi_methods,MI_MATRIX=mi_matrices,MI_EVENTS=mi_events,
 MODEL_PARAMETERS=parameters,COEF_SUMMARY=coef_summary,LAMBDA=lambda_table,FOLD_COUNTS=fold_table,
 ENSEMBLE_QC=ensemble_qc,INTERNAL_AUDIT=internal_audit,
 DEPLOYMENT=bind_rows(deployment_internal_table,deployment_external_table),DEPLOYMENT_DIFF=deployment_incremental_table,
 MISSING_DATA_STRATEGY=missing_data_strategy_comparison,EXTERNAL_DELONG=external_delong_table,
 BG_PROCESS=measurement_process,ROC_PLOT_DATA=roc_plot_data,CALIBRATION_PLOT_DATA=calibration_plot_data,
 RUNTIME=runtime,NOTES=notes)
wb <- openxlsx::createWorkbook()
header_style <- openxlsx::createStyle(fgFill="#24415A",fontColour="#FFFFFF",textDecoration="bold",wrapText=TRUE)
status_review_style <- openxlsx::createStyle(fontColour="#9C5700",fgFill="#FFF2CC")
for(nm in names(results_sheets)) {
  d <- as.data.frame(results_sheets[[nm]],stringsAsFactors=FALSE)
  # Avoid empty worksheet failures and ensure all output is scalar columns.
  if(!ncol(d)) d <- data.frame(note="No records")
  if(anyDuplicated(names(d)))stop("Duplicate output headers: ",nm)
  openxlsx::addWorksheet(wb,nm,gridLines=FALSE)
  openxlsx::writeData(wb,nm,d,headerStyle=header_style,withFilter=nrow(d)>0L,keepNA=FALSE)
  openxlsx::freezePane(wb,nm,firstRow=TRUE)
  openxlsx::setRowHeights(wb,nm,rows=1,heights=30)
  widths <- vapply(seq_along(d),function(j) {
    vals <- as.character(d[[j]]); lens <- nchar(vals,allowNA=TRUE,keepNA=TRUE)
    max(12,min(65,max(c(nchar(names(d)[j])+2,lens[is.finite(lens)]+2))))
  },numeric(1))
  openxlsx::setColWidths(wb,nm,cols=seq_along(widths),widths=widths)
  if("status"%in%names(d) && nrow(d)) {
    rr <- which(d$status%in%c("REVIEW","SMOKE"))+1L
    if(length(rr))openxlsx::addStyle(wb,nm,status_review_style,rows=rr,cols=match("status",names(d)),stack=TRUE)
  }
}
report_path <- file.path(output_dir,if(analysis_mode=="final")"R2_RESULTS.xlsx"else"R2_SMOKE_RESULTS.xlsx")
openxlsx::saveWorkbook(wb,report_path,overwrite=TRUE)
stopifnot(file.exists(report_path),identical(openxlsx::getSheetNames(report_path),names(results_sheets)))
writeLines(capture.output(sessionInfo()),file.path(output_dir,"R2_sessionInfo.txt"))
write.csv(runtime,file.path(output_dir,"R2_runtime.csv"),row.names=FALSE)
# Reject any concurrent modification of the master inputs before marking completion.
if (!identical(as.character(tools::md5sum(c(mimic_file,eicu_file))), run_signature$source_md5))
  stop("R0 master inputs changed during R2; results are not valid for downstream analysis")
# COMPLETE means computation finished, not historical equivalence. PASS is
# intentionally stricter than original >=95% success rule and requires review
# of any historical drift, including confidence limits.
if(analysis_mode=="smoke") {
  writeLines(c("R2 SMOKE COMPLETE - NOT FOR PUBLICATION","Run final mode for formal analysis."),
             file.path(output_dir,"R2_SMOKE_COMPLETE.txt"))
} else {
  writeLines(c("R2 COMPUTATION COMPLETE",paste("Version:",script_version),paste("Public release:",public_release_revision),paste("Completed:",Sys.time()),
    "Inspect R2_RESULTS.xlsx; a REVIEW marker is not proof of an error.",
    "Private artifacts contain patient-level data; do not upload without need."),file.path(output_dir,"R2_COMPLETE.txt"))
  if(all(qc_rows$status=="PASS")) {
    writeLines(c("R2 PASS",paste("Version:",script_version),"All formal runs and manuscript-rounding checks passed."),file.path(output_dir,"R2_PASS.txt"))
  } else {
    writeLines(c("R2 REVIEW",paste("Version:",script_version),
      qc_rows$test[qc_rows$status!="PASS"],
      "Do not overwrite original manuscript results until differences have been reviewed."),file.path(output_dir,"R2_REVIEW.txt"))
  }
}
cat("\n========== R2 RESULTS ==========\n")
print(qc_rows,row.names=FALSE);print(results_sheets$TABLE2_PRIMARY,row.names=FALSE)
cat("\nReport: ",report_path,"\n",sep="")
invisible(report_path)
}

# Source the whole script. Interrupted runs leave no PASS marker; rerun with
# unchanged inputs/settings to resume saved bootstrap draws.
tryCatch(r2_main(),error=function(e) {
  for(nm in c("R2_PASS.txt","R2_REVIEW.txt","R2_COMPLETE.txt","R2_SMOKE_COMPLETE.txt")) {
    f <- file.path(out_dir,nm); if(file.exists(f))unlink(f)
  }
  writeLines(c("R2 FAILED",paste("Mode:",run_mode),paste("Time:",Sys.time()),
    conditionMessage(e),"Existing output files may be incomplete/stale. Do not use as final results."),
    file.path(out_dir,"R2_FAILED.txt"))
  stop("R2 failed: ",conditionMessage(e),"\nSee R2_FAILED.txt in ",out_dir,call.=FALSE)
})
