# Model parameters

These four CSV files contain the fitted parameters for the two primary ridge logistic regression model sets and the two separately fitted fixed missing-data handling models. They are unmodified exports of the archived R2 analysis, not newly fitted models. They contain model-level parameters only, not individual patient records or individual predictions.

## Prediction target

Both `M12_L24` and `M24_L24` estimate 28-day post-landmark in-hospital mortality in the common 24-h landmark cohort of ICU patients with COPD and documented hypercapnic acidosis. The model names refer to the 12-h and 24-h information cutoffs, not different prediction landmarks or different follow-up periods. Model development used the MIMIC-IV cohort (1,009 patients, 201 events); eICU-CRD was used for external validation. See the manuscript, Supplementary Table S1, the SQL extraction scripts and `R/R2_Primary_Model_Reproduction.R` for eligibility, predictor extraction, validation and time-window details.

## Files

| File | Data rows (excluding header) | Contents |
| --- | ---: | --- |
| `R2_complete_model_parameters.csv` | 440 | Two primary models, each with 20 development-imputation-specific fits and 11 coefficient records per fit (10 predictors plus intercept). Includes standardized and original-unit coefficients, training centers and scales, selected lambda, lambda.min, lambda.1se, alpha, development sample size and event count. |
| `deployment_frozen_coefficients_L24.csv` | 32 | Standardized-scale coefficients for two fixed missing-data handling models, each with 15 features and an intercept. |
| `deployment_frozen_imputation_rules_L24.csv` | 20 | Ten deterministic fill rules per model, with an indicator flag identifying predictors for which a missingness indicator is included. |
| `deployment_frozen_standardization_lambda_L24.csv` | 30 | Development-derived centers and scales for the 15 features per fixed missing-data handling model, plus selected lambda. |

## Predictor names and units

Use the predictor values after the original extraction and data preparation rules have been applied. The names below are the R2 analysis columns, not necessarily the names of the raw database fields. All times are relative to ICU admission.

| Predictor | `M12_L24` | `M24_L24` | Unit / coding |
| --- | --- | --- | --- |
| Age | `age` | `age` | years |
| Female sex | `female` | `female` | 0/1; 1 = female |
| Latest paired pH | `m12_ph` | `m24_ph` | pH |
| Latest paired PaCO2 | `m12_pco2` | `m24_pco2` | mmHg |
| Median heart rate | `m12_hr_median_6_12h` | `m24_hr_median_12_24h` | beats/min; (6,12] or (12,24] h |
| Last respiratory rate | `m12_rr_last_by_12h` | `m24_rr_last_by_24h` | breaths/min |
| Median SpO2 | `m12_spo2_median_6_12h` | `m24_spo2_median_12_24h` | percent; (6,12] or (12,24] h |
| Last GCS | `m12_gcs_last_by_12h` | `m24_gcs_last_by_24h` | points (3-15) |
| Last BUN | `m12_bun_last_by_12h` | `m24_bun_last_by_24h` | mg/dL; -6 to +12 or +24 h |
| Ongoing invasive mechanical ventilation | `imv_status_12h` | `imv_status_24h` | 0/1; 1 = positive recorded status |

The source definitions, including database-specific measurement and documentation rules, are required for valid comparison. No additional winsorization or log transformation was used in R2.

## Primary multiple-imputation model sets

Select a `model` and a `development_imputation` (1-20) in `R2_complete_model_parameters.csv`. Each such group has exactly one `(Intercept)` row and ten predictor rows. The intercept has `NA` center and scale by design.

For a completed predictor vector `x`, either use the standardized coefficients with that fit's own development means and SDs:

```text
z_j = (x_j - center_j) / scale_j
eta = standardized_intercept + sum(standardized_coefficient_j * z_j)
```

or, equivalently, use the original-unit coefficients:

```text
eta = original_unit_intercept + sum(original_unit_coefficient_j * x_j)
```

Calculate the probability as `plogis(eta)` and clip it to `[1e-6, 1 - 1e-6]`, as in R2. Do not standardize inputs again when using the original-unit coefficients. Use the selected `lambda` as recorded; the coefficient estimates already incorporate ridge penalization.

For the study's primary full-cohort prediction procedure, outcome-excluded multiple imputation produces 20 completed evaluation datasets. Each of the 20 development fits is applied to each of those 20 completed datasets. The 400 constituent probabilities per patient per information cutoff are averaged, with the same probability clipping applied. Do not average the coefficients, linear predictors or logits to obtain the ensemble probability. Reproduce the original imputation, prediction and validation procedure through R2 and its shared engine. The coefficient CSV alone does not contain the MICE imputation objects, donor data, or a self-contained missing-value imputation procedure for a new individual patient. The fixed fill rules in the other three files are **not** the primary MI procedure.

## Fixed missing-data handling models (exploratory; Supplementary Table S16)

Use the three `deployment_frozen_*.csv` files together, filtering each to the same `model`. These are separate ridge models, not the primary MI coefficients with a different imputation method.

1. Start from the ten source predictor values, using the original variable definitions and units. For each source predictor, identify missing or non-finite numeric values before filling.
2. If `missingness_indicator_in_model` is `TRUE`, create the feature named `<source_predictor>__missing`: 1 if the original numeric value was missing or non-finite, otherwise 0. Each model includes five such features (HR, RR, SpO2, GCS and BUN). Retain these flags before any imputation.
3. Replace missing/non-finite source predictor values using `deterministic_fill_value` (MIMIC development median or mode) from the fill-rule file. Do not estimate new fill values using the evaluation cohort.
4. For all 15 features (including the indicators), join by `model` and `feature` to obtain `center`, `scale` and `coefficient_on_standardized_scale`. Standardize using the supplied development parameters: `z_j = (x_j - center_j) / scale_j`.
5. Compute `eta = intercept + sum(coefficient_j * z_j)`, where the intercept is the coefficient of `(Intercept)` and is not standardized. Calculate `p = plogis(eta)` and clip to `[1e-6, 1 - 1e-6]`. The supplied coefficients already reflect the selected lambda; no refitting or recalibration is performed.

Match parameters by feature name, not by position alone. The fixed models are exploratory research models, not independently validated clinical deployment tools; a numeric prediction does not establish eligibility or real-time measurement availability. Their parameters are not those of the separate intercept-only recalibration analysis.

## Provenance and integrity

The CSVs were copied byte-for-byte from the archived R2 output. The primary coefficient and preprocessing fields were cross-checked against the separate original R2 coefficient and standardization audit exports. All 40 primary coefficient groups, the two fixed-model feature sets, the positive scales and consistent lambda values were checked. The original-unit and standardized-scale primary coefficients were also checked algebraically with synthetic inputs. No fitting, re-imputation or performance estimation was repeated when packaging these files.

SHA-256 digests of the original CSV exports:

| File | SHA-256 |
| --- | --- |
| `R2_complete_model_parameters.csv` | `b72c3a9f37d017b8c006def5ea5e8bdfdf555fc11b4c6f70d15989794db03bad` |
| `deployment_frozen_coefficients_L24.csv` | `95ff25d66436fa66d12056bc95a8d648fd57b224fb03a981fa739dbaf139cc65` |
| `deployment_frozen_imputation_rules_L24.csv` | `c633e6a23256d43dc8d9eaa54fe8cfeff416e99f52626aefdb6bec13d25f0b45` |
| `deployment_frozen_standardization_lambda_L24.csv` | `09ae416fbab392112e3418bc4ed4bd8deb5bfad68da10a16a0d1c60a90fd860d` |

The source paths in the R2 output are `Models/R2_complete_model_parameters.csv` and `Audit/deployment_frozen_*.csv`. Keep raw data, patient-level predictions, RDS/MICE objects, audit files with patient identifiers and checkpoints private. Release of these aggregate model parameters remains subject to the applicable data-use agreements and institutional requirements. These files are provided for research reproducibility, not clinical use.
