# R Analysis Guide

This guide describes the R implementation of **Comparative prognostic performance of later versus earlier clinical information in ICU patients with COPD and documented hypercapnic acidosis: a paired landmark analysis with external validation**. It accompanies the [main README](README.md), [SQL Code Guide](SQL_Code_Guide.md), and [model parameter documentation](Models/README.md). It covers the released scripts, their local input/output contracts, formal run settings, quality-control (QC) checks, and the locations of manuscript results. It does not introduce additional analyses or alter the released statistical code.

Both primary models predict 28-day post-landmark in-hospital mortality in the **same 24-h landmark cohort**. `M12_L24` uses information through 12 h and `M24_L24` through 24 h. The earlier information cutoff is not a separate prediction landmark. The MIMIC-IV v3.1 development cohort comprises 1,009 patients (201 events); the eICU-CRD v2.0 external validation cohort comprises 2,112 patients (249 events).

## 1. Software environment

Use a consistent R environment for all modules. The historical formal R2 run recorded R 4.6.0. Its package versions, also used as the reference in the public R2 script, are:

| Package | Historical version |
| --- | --- |
| readxl | 1.4.5 |
| openxlsx | 4.2.8.1 |
| dplyr | 1.2.1 |
| tidyr | 1.3.2 |
| ggplot2 | 4.0.3 |
| mice | 3.19.0 |
| glmnet | 4.1-10 |
| pROC | 1.19.0.1 |
| PRROC | 1.4 |
| future | 1.70.0 |
| future.apply | 1.20.2 |

R00 and R0 require `readxl` and `openxlsx`; R1 requires `openxlsx`; R3 requires `pROC`, `PRROC`, and `openxlsx`. R2 requires the complete package set above. R4-R7 require `dplyr`, `tidyr`, `mice`, `glmnet`, `pROC`, `PRROC`, `future`, `future.apply`, and `openxlsx`, and reuse the formal R2 analysis engine. Install the required packages and their dependencies in advance. The scripts check dependencies rather than automatically installing or upgrading them. A difference from the historical environment may affect numerical results. R4-R7 check the R version and critical package versions against the saved R2 configuration; do not change these versions between runs.

The historical R2 run used a Windows environment; the scripts expose configurable paths rather than requiring its original drive letters. Use the runtime tables, session records, and QC results to evaluate reproduction on another platform. No independent reproduction on every platform is claimed.

## 2. Script index and dependencies

| Module | Script | Required upstream outputs | Default local output location |
| --- | --- | --- | --- |
| R00 | [R00_Import_and_Assemble_SQL_Exports.R](R/R00_Import_and_Assemble_SQL_Exports.R) | 22 SQL exports or 14 historical workbooks | `data_private/prepared/` |
| R0 | [R0_Data_Preparation_QC_Public.R](R/R0_Data_Preparation_QC_Public.R) | R00 prepared workbooks, manifest, PASS marker | `results_private/R0_Data_QC/` |
| R1 | [R1_Clinical_Characteristics_Source_QC.R](R/R1_Clinical_Characteristics_Source_QC.R) | R0 master and S2 objects | `results_private/R1_Clinical_QC/` |
| R2 | [R2_Primary_Model_Reproduction.R](R/R2_Primary_Model_Reproduction.R) | R0 master objects; supplied engine reference | `results_private/R2_Primary_Model/` |
| Engine | [R2_engine.R](R/R2_engine.R) | Data-free shared helper reference; not a separate analysis | Formal R2 writes a verified copy in its output directory |
| R3 | [R3_Severity_Score_Benchmarks.R](R/R3_Severity_Score_Benchmarks.R) | R0 master objects; formal R2 bundle and status | `results_private/R3_Severity_Scores/` |
| R4 | [R4_Equal_Window_and_Predictor_Ablation.R](R/R4_Equal_Window_and_Predictor_Ablation.R) | R0 master objects; formal R2 bundle and engine | `results_private/R4_Equal_Window_Ablation/` |
| R5 | [R5_Clinical_Trajectory.R](R/R5_Clinical_Trajectory.R) | R0 master objects; formal R2 bundle and engine | `results_private/R5_Clinical_Trajectory/` |
| R6 | [R6_MI_and_Nonlinearity.R](R/R6_MI_and_Nonlinearity.R) | R0 master objects; formal R2 bundle, engine and four MICE objects | `results_private/R6_MI_and_Nonlinearity/` |
| R7 | [R7_Final_Supporting_Analyses.R](R/R7_Final_Supporting_Analyses.R) | R0 master objects; formal R2 bundle and engine | `results_private/R7_Final_Supporting_Analyses/` |

Run R00, R0, R1, R2, and then R3-R7 in order for a complete reproduction. R1 does not generate an input for R2. Once R0 and formal R2 have been completed and reviewed, R3-R7 can be run independently of one another. R3 uses its own score-mapping and metric functions; R4-R7 use the R2 engine saved in the formal R2 output directory. Do not run `R2_engine.R` as a numbered analysis step.

## 3. Local data preparation

### 3.1 Configure local paths

Run from the repository root in R or RStudio. Keep input, prepared, and reference directories separate, and do not nest the prepared directory within the input or reference directory. Keep all data and results in protected local storage.

```r
root <- normalizePath(".", winslash = "/", mustWork = TRUE)
Sys.setenv(
  COPD_PROJECT_ROOT = root,
  COPD_INPUT_DIR = file.path(root, "data_private", "input"),
  COPD_PREPARED_DIR = file.path(root, "data_private", "prepared"),
  COPD_RESULTS_DIR = file.path(root, "results_private"),
  COPD_INPUT_MODE = "sql"
)
Sys.unsetenv("COPD_REFERENCE_DIR")
```

The directories may instead be absolute paths outside the repository. For example, an authorized researcher using existing historical workbooks can change `COPD_INPUT_DIR` to the directory containing those files and set `COPD_INPUT_MODE = "legacy"`. The default mode in R00 is `legacy`; select the intended mode explicitly.

### 3.2 Two input modes

- **SQL mode:** export the final results of modules 01-11 for each database (22 files total), using the exact names and formats described in the SQL Code Guide. R00 accepts CSV or single-sheet XLSX. It assembles modules 01-05 using explicit ID matching and column selection, and stages module 06 and A-E as separate workbooks. Do not perform an additional manual merge or sort one file independently of the others.
- **Legacy mode:** use the 14 previously assembled single-sheet XLSX workbooks. R00 accepts the canonical ASCII filenames and the four historical Chinese basenames listed in its `LEGACY_NAMES` mapping. It copies the original workbooks with byte-level MD5 verification, preserving their contents and row order. Do not supply multiple accepted names for the same input.

An optional `COPD_REFERENCE_DIR` is supported only in SQL mode. Point it to a complete, separately stored authorized set of the 14 historical workbooks for alignment to historical row order and field-level comparisons. A mismatch is reported rather than silently repaired. Without a reference, R00 retains SQL-01 row order; the exact historical patient order and individual values are not established by the staging checks alone. Even with the same seed, different patient or hospital ordering can change resampling results.

The prepared contract is seven workbooks per database:

| File suffix | Purpose | MIMIC rows x columns | eICU rows x columns |
| --- | --- | ---: | ---: |
| `-24.xlsx` | Integrated primary cohort (01-05) | 1,009 x 107 | 2,112 x 94 |
| `-06.xlsx` | Upstream index cohort / early paired blood-gas availability | 9,111 x 64 | 9,868 x 98 |
| `-A.xlsx` | Equal-width windows (07) | 1,009 x 7 | 2,112 x 7 |
| `-B.xlsx` | Severity scores (08) | 1,009 x 60 | 2,112 x 168 |
| `-C.xlsx` | Diagnosis and cohort flow (09) | 1,009 x 59 | 2,112 x 170 |
| `-D.xlsx` | GCS and intubation QC (10) | 1,009 x 87 | 2,112 x 215 |
| `-E.xlsx` | Treatment and source QC (11) | 1,009 x 502 | 2,112 x 606 |

### 3.3 Run R00 and R0

```r
source(file.path(root, "R", "R00_Import_and_Assemble_SQL_Exports.R"), encoding = "UTF-8")
# Inspect the fresh R00_PASS.txt and manifests before proceeding.
source(file.path(root, "R", "R0_Data_Preparation_QC_Public.R"), encoding = "UTF-8")
# Inspect the fresh R0_PASS.txt and R0_QC.xlsx before downstream analysis.
```

R00 writes `R00_source_manifest.csv`, `R00_prepared_manifest.csv`, `R00_sessionInfo.txt`, and `R00_PASS.txt`; inspect `R00_alignment_QC.csv` when produced. R0 checks the prepared file hashes against the R00 manifest, checks schema and ID agreement, and joins A-E to the primary datasets. Added fields retain source-specific prefixes (`a__` through `e__`), where applicable. The original model inputs are retained; source-audit fields do not replace them.

| R0 output | Contents |
| --- | --- |
| `MIMIC_master.rds` | 1,009 rows x 723 columns; 201 outcome events |
| `EICU_master.rds` | 2,112 rows x 1,147 columns; 249 outcome events |
| `MIMIC_S2.rds` | Upstream index cohort (9,111 stays) and associated group-level information |
| `EICU_S2.rds` | Upstream index cohort (9,868 stays) and associated group-level information |
| `R0_QC.xlsx` | `QC_CHECKS`, `INPUT_FILES`, `MODEL_MISSING`, `OVERLAP_FIELDS`, `FIELD_DICTIONARY`, `FLOW_SUMMARY`, `S2_SUMMARY`, `MODEL_SPECS`, `NOTES` |
| `R0_sessionInfo.txt`, `R0_PASS.txt` | Environment record and successful QC marker |

S2 objects are separate from the primary landmark master objects; the S2 comparison is not restricted to the landmark cohort. Repeated cohort-level values originating in the SQL C/E modules are not independent patient measurements and must not be summed over rows. Keep all R0 objects private. R1-R7 read these validated objects rather than reimporting the original Excel workbooks.

## 4. Run the formal analysis

Set formal mode and worker options explicitly. The allowed worker settings for R2 and R4-R7 are `1` or `2`; one worker uses sequential execution and can reduce simultaneous memory use. The following configuration uses two workers and permits resumption from compatible checkpoints.

```r
Sys.setenv(
  COPD_R2_MODE = "final", COPD_R4_MODE = "final",
  COPD_R5_MODE = "final", COPD_R6_MODE = "final", COPD_R7_MODE = "final",
  COPD_R2_WORKERS = "2", COPD_R4_WORKERS = "2", COPD_R5_WORKERS = "2",
  COPD_R6_WORKERS = "2", COPD_R7_WORKERS = "2",
  COPD_R2_RESTART_CHECKPOINTS = "0", COPD_R4_RESTART_CHECKPOINTS = "0",
  COPD_R5_RESTART_CHECKPOINTS = "0", COPD_R6_RESTART_CHECKPOINTS = "0",
  COPD_R7_RESTART_CHECKPOINTS = "0"
)
```

Run one script at a time, reviewing its QC workbook and status before continuing. The configuration can be recreated in a new R session if needed.

```r
source(file.path(root, "R", "R1_Clinical_Characteristics_Source_QC.R"), encoding = "UTF-8")
source(file.path(root, "R", "R2_Primary_Model_Reproduction.R"), encoding = "UTF-8")
source(file.path(root, "R", "R3_Severity_Score_Benchmarks.R"), encoding = "UTF-8")
source(file.path(root, "R", "R4_Equal_Window_and_Predictor_Ablation.R"), encoding = "UTF-8")
source(file.path(root, "R", "R5_Clinical_Trajectory.R"), encoding = "UTF-8")
source(file.path(root, "R", "R6_MI_and_Nonlinearity.R"), encoding = "UTF-8")
source(file.path(root, "R", "R7_Final_Supporting_Analyses.R"), encoding = "UTF-8")
```

### 4.1 Optional smoke tests

R2 and R4-R6 support `smoke` mode using two imputations, two iterations and three internal/external resamples for the reduced analyses. R2 also reduces its fixed missing-data model bootstrap runs. Smoke outputs are separate and are not eligible for manuscript reporting or as formal R2 inputs. For example, set `COPD_R2_MODE = "smoke"`, run R2, then explicitly restore `COPD_R2_MODE = "final"` before running the formal analysis. By default the R2 smoke directory is `R2_SMOKE_NOT_FOR_PUBLICATION/`; R4-R6 append `_SMOKE_NOT_FOR_PUBLICATION` to their output paths. Even an R4-R6 smoke run requires the completed formal R2 objects. R00, R0, R1 and R3 do not have a reduced analysis mode; R7 supports `final` only.

### 4.2 Advanced output overrides

Defaults are recommended. If custom paths are required, the scripts support these environment variables:

| Variable | Purpose |
| --- | --- |
| `COPD_REVISION_R0_DIR` | R0 output and downstream R0 input directory |
| `COPD_REVISION_R1_DIR` | R1 output directory |
| `COPD_REVISION_R2_DIR` | Formal R2 output; default R2 input for downstream analyses |
| `COPD_R2_ENGINE_REFERENCE` | Supplied, unedited engine reference; defaults to `R/R2_engine.R` beneath the project root |
| `COPD_R3_OUTPUT_DIR` through `COPD_R7_OUTPUT_DIR` | Individual supporting-module output directories (`COPD_REVISION_R3_DIR` is also supported as the fallback for R3) |
| `COPD_R3_R2_INPUT_DIR` through `COPD_R7_R2_INPUT_DIR` | Individual supporting-module overrides for the formal R2 input directory |

Do not place outputs in an upstream input directory. If rerunning R00/R0 or R2, do not reuse stale downstream outputs. Keep all outputs for a run together with their configuration and QC records.

## 5. Analysis implementation and outputs

All paths below are relative to the corresponding module's default output directory listed in Section 2. For R1 the primary output is a workbook. R2 uses `Tables/`, `PlotData/`, `Models/`, and `Audit/` as appropriate; R3-R7 additionally write named CSV tables in `Tables/`. The result workbooks contain QC and analysis notes as well as numerical results.

### R1 - Clinical characteristics and source QC

R1 describes the original and revised variables without imputation or model fitting. It produces `R1_RESULTS.xlsx` (31 worksheets), including `TABLE1_REVISED`, `FIGURE1_FLOW`, `S2_MIMIC`, `S2_EICU`, `MODEL_MISSING`, `GCS_AUDIT`, `GCS_SOURCE_PATTERNS`, `SEDATION_AUDIT`, `TREATMENT_SOURCE`, `TREATMENT_OLD_NEW`, `BG_PROCESS`, `DIAGNOSIS_FLAGS`, `ADMISSION_DIAGNOSES`, `PREDICTORS_12_24`, and `OUTCOME_DISCHARGE`.

- Revised documented NIV and vasopressor evidence is used for the revised descriptive tables, while historical definitions are retained for audit. These are not additions to the primary prediction models.
- GCS numerical component and medication/timing audits describe recorded evidence rather than proving intubation, sedation depth, or real-time availability. The eICU source lacks an exact equivalent of the MIMIC ETT-specific verbal label.
- GCS medians and quartiles preserve fractional sample quantiles (up to two decimal places). This is display precision, not a change to the score or quantile calculation.
- Check `QC_CHECKS`, `INPUTS`, `NOTES`, `SESSION`, and `R1_PASS.txt`. For Figure 1, the eICU landmark exclusions are 46 deaths, 36 hospital departures, and 310 ICU departures, in the mutually exclusive order implemented by the source audit.

### R2 - Primary models, validation and fixed missing-data handling

The locked primary analysis settings are:

| Item | Formal setting |
| --- | --- |
| Outcome | `death_28d_after_landmark` |
| Landmark | 24 h for both information cutoffs |
| Model specifications | `M12_L24`, `M24_L24`; ten predictor domains each |
| Multiple imputation | 20 completed datasets per model/cohort, 10 iterations; PMM with five donors and logistic method for binary variables as specified by the engine |
| Outcome in primary MICE predictor matrix | Excluded in both databases, including evaluation resamples |
| Model fitting | Ridge logistic regression (`alpha = 0`), 10-fold CV, `lambda.min` |
| Preprocessing | Development-derived centers/scales; fitted within each outer training sample as implemented |
| Internal validation | 200 patient-level bootstrap resamples, full procedure repeated, optimism correction |
| External validation | 500 hospital-cluster bootstrap resamples, fixed MIMIC models, repeat outcome-excluded evaluation imputation |
| RNG | Seed `20260724`; L'Ecuyer-CMRG, Inversion, Rejection |

For each cutoff, predictions average the probabilities over the 20 development fits and the 20 completed evaluation datasets, rather than averaging coefficients or logits. Individual probabilities are clipped as implemented in the engine. The fixed missing-data handling analysis is a separate model pipeline: training-derived deterministic fills, five missingness indicators and separate ridge fits. It is not the primary MI model with a different imputation rule. Its internal and external resampling uses 200 and 500 draws, respectively.

Primary outputs:

| File | Contents |
| --- | --- |
| `R2_RESULTS.xlsx` | `TABLE2_PRIMARY`, `PAIRED_DIFF`, `CALIBRATION`, `DEPLOYMENT`, `DEPLOYMENT_DIFF`, model/MI/reproduction QC and other audit sheets |
| `Tables/MANUSCRIPT_primary_performance_L24.csv` | Main performance and calibration estimates |
| `Tables/MANUSCRIPT_primary_incremental_L24.csv` | Primary paired differences |
| `Tables/deployment_frozen_pipeline_performance_L24.csv` | Fixed missing-data model performance |
| `Tables/deployment_frozen_pipeline_incremental_L24.csv` | Fixed missing-data paired differences |
| `PlotData/ROC_curve_data_L24.csv`, `PlotData/ROC_AUC_annotations_L24.csv` | ROC plotting results |
| `PlotData/Calibration_curve_data_L24.csv`, `PlotData/Calibration_annotations_L24.csv` | Calibration plotting results |
| `Models/R2_complete_model_parameters.csv` | 440 records: 40 fits with ten predictors plus intercept |
| `Audit/deployment_frozen_coefficients_L24.csv` | 32 fixed-model coefficient records |
| `Audit/deployment_frozen_imputation_rules_L24.csv` | 20 deterministic fill-rule records |
| `Audit/deployment_frozen_standardization_lambda_L24.csv` | 30 feature standardization/lambda records |
| `R2_primary_bundle.rds`, `R2_engine.R` | Downstream analysis objects and verified engine |
| `R2_runtime.csv`, `R2_sessionInfo.txt` | Actual environment and run settings |

Retain the formal R2 output directory, including its MICE objects, for the supporting analyses. The supplied data-free engine reference is checked before fitting. Formal R2 verifies the generated engine expressions and writes the canonical reference bytes to its output directory (archived MD5 `d3922a3a42557c75113b15395ce89b88`, with CRLF normalization of the supplied reference). Do not edit this engine or replace the formal output copy with the reduced smoke engine. R3 does not need the engine file; R4-R7 verify the formal engine integrity.

The historical primary analysis reference for the upper external 24-h Brier score CI is 0.099, consistent with the final Table 2 and the archived unrounded estimate (approximately 0.099471). The public R2 corrects the obsolete rounded QC reference (0.100); it does not change the estimate or its calculation.

### R3 - Established ICU severity score benchmarks (S10)

R3 uses the MIMIC derived score totals `b__sapsii`, `b__oasis`, `b__sofa`, and eICU totals `b__sapsii_recalculated`, `b__oasis_local_total`, `b__full_sofa_recalculated`. The original eICU SAPS II/SOFA totals are QC fields, not the formal reference scores. Component-point availability is not equivalent to raw measurement completeness. These scores are retrospective first-day references, not verified real-time 24-h predictors.

Each score is mapped to the study outcome using a separate logistic regression fitted in MIMIC; the resulting intercept and coefficient are applied unchanged to eICU. The original published mortality probabilities are not used. R3 replays the same 200 patient-level and 500 hospital-cluster draws as R2. Internal score mappings are refitted; external score predictions remain fixed and are paired with the saved R2 bootstrap results. Use `R3_RESULTS.xlsx`, `Tables/SCORE_SUMMARY.csv`, `Tables/COMPONENT_MISSING.csv`, `Tables/SCORE_RISK_MODELS.csv`, `Tables/PERFORMANCE_TABLE.csv`, `Tables/CALIBRATION_TABLE.csv`, and `Tables/PAIRED_COMPARISONS.csv`.

### R4 - Equal-width windows, ablation and complete cases (S6, S15)

`Primary` reuses R2. `Equal_window` replaces the 24-h HR/SpO2 medians with the (18,24] h fields from module A; the 12-h model is unchanged. `NoGCS`, `NoIMV`, `NoGCS_IMV`, and `NoAcidBase` remove the specified predictors from both imputation and fitting. Acid-base exclusion does not alter the original cohort eligibility. `Complete_case` restricts both cutoffs to the joint complete-case sample (MIMIC 965 patients/193 events; eICU 1,158 patients/135 events), without MI. The complete-case resampling is specific to those restricted cohorts.

Use `R4_RESULTS.xlsx` and `Tables/PERFORMANCE_TABLE.csv`, `Tables/PAIRED_DIFFERENCES.csv`, `Tables/GAIN_CONTRASTS.csv`, `Tables/ABSOLUTE_CONTRASTS.csv`, `Tables/WINDOW_QC.csv`, and `Tables/EQUAL_WINDOW_QC.csv`. The historical S6 audit tables document earlier analysis differences, including the NoGCS comparison; do not substitute those historical reference values for the final revised results.

### R5 - Clinical trajectory model (S11)

`Trajectory24` retains the ten original 24-h predictors and adds five trajectory variables: change in paired pH, change in paired PaCO2, new paired blood-gas availability during 12-24 h, IMV 0-to-1, and IMV 1-to-0. A carried-forward blood-gas record yields zero recorded change, not evidence of physiological stability. IMV transition flags describe recorded states at the two cutoffs, not necessarily exact procedure events. The main added-value comparison is `Trajectory_added_value` (Trajectory24 versus M24_L24). Use `R5_RESULTS.xlsx` and `Tables/BG_TRAJECTORY.csv`, `Tables/IMV_TRANSITIONS.csv`, `Tables/PERFORMANCE_TABLE.csv`, `Tables/CALIBRATION_TABLE.csv`, and `Tables/PAIRED_DIFFERENCES.csv`.

### R6 - Outcome-inclusive development MI and nonlinearity (S13, S14)

`OutcomeMI12` and `OutcomeMI24` include the observed outcome as an auxiliary variable only during MIMIC development imputation, including internal bootstrap development. Outcome-excluded completed predictors are used in every performance evaluation, including MIMIC apparent and bootstrap evaluations and eICU validation. `Spline12` and `Spline24` retain outcome-excluded imputation and add one nonlinear restricted cubic spline term for each of seven continuous predictors (17 predictor terms in total). Knots are the observed development 10th, 50th and 90th percentiles, with the scripted distinct-value fallback for ties. Knots are re-estimated within internal training resamples and frozen for external evaluation; nonlinear terms are constructed after raw-variable imputation.

In addition to the formal R2 bundle and engine, R6 reads these four private files from R2's `Models/` subdirectory:

```text
MICE_MIMIC_M12_L24_L24.rds
MICE_MIMIC_M24_L24_L24.rds
MICE_eICU_M12_L24_L24.rds
MICE_eICU_M24_L24_L24.rds
```

Use `R6_RESULTS.xlsx` and `Tables/COEFFICIENT_COMPARISON.csv`, `Tables/PERFORMANCE_TABLE.csv`, `Tables/PAIRED_DIFFERENCES.csv`, `Tables/GAIN_CONTRASTS.csv`, `Tables/SPLINE_KNOTS.csv`, `Tables/SPLINE_SHAPES.csv`, and `Tables/BOOT_MI_QC.csv`. `BOOT_KNOTS_ALL.csv` records the internal training knots. The outcome-inclusive and spline analyses are separate sensitivity analyses, not replacements for the original linear, outcome-excluded models.

### R7 - Final supporting analyses (S7, S12, S17 and Figure 5)

R7 evaluates fixed full-cohort model predictions within subgroups, performs intercept-only recalibration, examines the eICU entry-restricted IMV proxy and unknown hospital discharge status, and computes DCA. It does not refit subgroup-specific models. The MIMIC subgroup estimates are apparent, not optimism-corrected. MIMIC first-listed diagnoses and eICU primary-priority diagnoses are different database-specific constructs; no usable primary ICD code is not a negative diagnosis.

| Analysis | Result tables under `Tables/` | Resampling / interpretation |
| --- | --- | --- |
| New paired blood-gas availability | `SUBGROUP_COUNTS.csv`, `SUBGROUP_PERFORMANCE.csv`, `SUBGROUP_PAIRED.csv`, `SUBGROUP_CONTRASTS.csv`; `analysis = New_BG_S7` | 500 MIMIC patient-level and 500 eICU hospital-cluster draws, fixed predictions; sample full cohort before subgroup restriction |
| Diagnostic subgroups | Same four subgroup files; `analysis = Diagnosis_any_position` or `Diagnosis_primary` | Same fixed-prediction draws; exclude unknown primary ICD from the two known-primary groups |
| Intercept-only recalibration | `RECALIBRATION_SHIFTS.csv`, `RECALIBRATION_PERF.csv`, `RECALIBRATION_PAIRED.csv`, `RECALIBRATION_ABS.csv`, `RECALIBRATION_GAIN.csv` | Update intercept on eICU; refit intercept within 500 hospital-cluster draws, fixed underlying risks; same-cohort update, not independent validation |
| IMV timing proxy | `IMV_PROXY_CROSSTAB.csv`, `IMV_PROXY_PERFORMANCE.csv`, `IMV_PROXY_PAIRED.csv`, `IMV_PROXY_ABS.csv`, `IMV_PROXY_GAIN.csv` | Re-impute eICU once with proxy values, apply original MIMIC fits, then evaluate fixed risks with 500 cluster draws; proxy is not a gold standard |
| Discharge ascertainment | `DISCHARGE_COUNTS.csv`, `DISCHARGE_PERFORMANCE.csv`, `DISCHARGE_PAIRED.csv`, `DISCHARGE_GAIN.csv` | Exclude 22 unknown-status eICU patients for sensitivity analysis (2,090 patients, 249 events); fixed risks and 500 cluster draws |
| Internal DCA | `DCA_CURVES.csv`, `DCA_SELECTED.csv`, `DCA_DECISION_COUNTS.csv`, `DCA_REPLAY.csv` | 200 full MI/ridge refits for paired optimism correction; verify replay against R2 |
| External DCA | Same DCA files | 1,000 hospital-cluster draws of fixed predictions; historical seed `20261018` with Mersenne-Twister |

DCA evaluates thresholds from 0.05 to 0.30 in steps of 0.01 and provides a selected-threshold table. It is exploratory; a net-benefit estimate does not establish a validated clinical intervention. For the fixed-prediction subgroup analyses, the seed schedule is `20260724 + 700000 + i` for MIMIC and `20260724 + 400000 + i` for eICU, with the full-cohort draw shared across the paired models and subgroup comparisons. Do not confuse these conditional intervals with the repeated-MI R2 primary intervals. `R7_RESULTS.xlsx` contains the corresponding 36 worksheets, including `ANALYSIS_NOTES`, `STATUS_NOTES`, and `BOOTSTRAP_QC`.

## 6. Locate manuscript tables and figure data

The analysis produces numerical results rather than reproducing the typesetting of the manuscript. Worksheet names below refer to the corresponding `R#_RESULTS.xlsx` files; CSVs are in `Tables/` unless otherwise specified. The codes retain full precision, so apply manuscript rounding only when reporting. All tables refer to the final revised analyses.

| Manuscript item | Module | Exact result worksheet(s) or source |
| --- | --- | --- |
| Table 1 | R1 | `TABLE1_REVISED`; `TABLE1_TREATMENT_AUDIT` for documentation-source checks |
| Table 2 | R2 | `TABLE2_PRIMARY`; `MANUSCRIPT_primary_performance_L24.csv` |
| S1 | SQL / R0 / R2 | Predictor definitions and windows in SQL and the R2 model specifications; R0 `MODEL_SPECS`, `FIELD_DICTIONARY`; this is a definition table, not a fitted-result table |
| S2 | R1 | `S2_MIMIC`, `S2_EICU`; `S2_AUDIT_MIMIC`, `S2_AUDIT_EICU`, `S2_SOURCE_COUNTS` |
| S3 | R1 | `MODEL_MISSING`, `GCS_AUDIT`, `GCS_SOURCE_PATTERNS`, `SEDATION_AUDIT`, `EICU_GCS_OBS_MISSING`; consult denominator definitions |
| S4 | R1 / R2 | `BG_PROCESS`; R2 `blood_gas_measurement_process_L24.csv` |
| S5 | R2 | `CALIBRATION`; `MANUSCRIPT_primary_performance_L24.csv` |
| S6 | R4 | `PERFORMANCE_TABLE`, `PAIRED_DIFFERENCES`, `GAIN_CONTRASTS`, `ABSOLUTE_CONTRASTS`; complete cases and predictor exclusion |
| S7 | R7 | `SUBGROUP_COUNTS`, `SUBGROUP_PERFORMANCE`, `SUBGROUP_PAIRED`, `SUBGROUP_CONTRASTS`; select `New_BG_S7` |
| S8 | R1 | `DIAGNOSIS_FLAGS`, `ADMISSION_DIAGNOSES`, `DIAGNOSIS_SUBGROUPS` |
| S9 | R1 | `TREATMENT_SOURCE`, `TREATMENT_OLD_NEW` |
| S10 | R3 | `SCORE_SUMMARY`, `PERFORMANCE_TABLE`, `CALIBRATION_TABLE`, `PAIRED_COMPARISONS` (Panels A-D, respectively) |
| S11 | R5 | `BG_TRAJECTORY`, `IMV_TRANSITIONS`, `PERFORMANCE_TABLE`, `CALIBRATION_TABLE`, `PAIRED_DIFFERENCES`; trajectory comparison against the original 24-h model |
| S12 | R7 | `SUBGROUP_COUNTS`, `SUBGROUP_PAIRED`, `SUBGROUP_CONTRASTS`; select `Diagnosis_any_position` and `Diagnosis_primary` |
| S13 | R6 | `PERFORMANCE_TABLE`, `PAIRED_DIFFERENCES`, `GAIN_CONTRASTS`, `COEFFICIENT_COMPARISON`; `OutcomeMI12`, `OutcomeMI24` and primary references |
| S14 | R6 | `PERFORMANCE_TABLE`, `PAIRED_DIFFERENCES`, `GAIN_CONTRASTS`; `Spline12`, `Spline24` and primary references; `SPLINE_KNOTS` for audit |
| S15 | R4 | `PERFORMANCE_TABLE`, `PAIRED_DIFFERENCES`, `GAIN_CONTRASTS`, `WINDOW_QC`; `Equal_window` and primary references |
| S16 | R2 | `DEPLOYMENT`, `DEPLOYMENT_DIFF`; `deployment_frozen_pipeline_performance_L24.csv` and `deployment_frozen_pipeline_incremental_L24.csv` |
| S17 | R7 | `RECALIBRATION_SHIFTS`, `RECALIBRATION_PERF`, `RECALIBRATION_PAIRED`, `RECALIBRATION_ABS`, `RECALIBRATION_GAIN` |
| S18 | R1 | `PREDICTORS_12_24`; `PAIRED_CHANGES` for audit |

Additional revision-stage source checks are in R1 `LACTATE`, `IMV_TIMING`, and `OUTCOME_DISCHARGE`, and R7 `IMV_PROXY_*`, `DISCHARGE_*` and `DCA_SELECTED` tables. Refer to `QC_CHECKS` and the analysis-specific notes before reporting any result. S1 and S2-S18 together with Tables 1-2 cover the manuscript table definitions and numerical analyses; the public code does not distribute patient-level source records.

| Figure | Result source |
| --- | --- |
| Figure 1 (cohort flow) | R1 `FIGURE1_FLOW`; `FLOW_RAW_QC` and `FLOW_OVERLAP` for source audit |
| Figure 2 (ROC) | R2 `PlotData/ROC_curve_data_L24.csv` and `PlotData/ROC_AUC_annotations_L24.csv` |
| Figure 3 (primary paired differences) | R2 `Tables/MANUSCRIPT_primary_incremental_L24.csv` |
| Figure 4 (supporting paired differences, eICU) | See row-level mapping below |
| Figure 5 (DCA) | R7 `Tables/DCA_CURVES.csv`; `Tables/DCA_SELECTED.csv` for selected thresholds |
| Figure S1 (calibration) | R2 `PlotData/Calibration_curve_data_L24.csv` and `PlotData/Calibration_annotations_L24.csv` |

Purely graphical layout scripts are not included in the public repository. The above files supply the statistical data needed to redraw the figures.

### Figure 4 source selection and final S7 intervals

For all Figure 4 rows select `dataset = eICU-CRD` and the three metrics `Delta_AUC`, `Delta_AUPRC`, `Brier_reduction`. Use the original `estimate`, `lower_95CI`, and `upper_95CI` fields without pre-rounding. Positive paired differences favor the later model or the 24-h model relative to its comparator. Brier reduction is the reference Brier score minus the comparison Brier score, rather than the opposite subtraction.

| Figure 4 row | Module and exact CSV (under `Tables/`) | Selection in addition to cohort and metric |
| --- | --- | --- |
| A. Primary analysis | R2 `MANUSCRIPT_primary_incremental_L24.csv` | Primary comparison |
| Joint complete-case | R4 `PAIRED_DIFFERENCES.csv` | `analysis = Complete_case` |
| Excluding GCS | R4 `PAIRED_DIFFERENCES.csv` | `analysis = NoGCS` |
| Excluding IMV | R4 `PAIRED_DIFFERENCES.csv` | `analysis = NoIMV` |
| Excluding GCS and IMV | R4 `PAIRED_DIFFERENCES.csv` | `analysis = NoGCS_IMV` |
| Excluding pH and PaCO2 | R4 `PAIRED_DIFFERENCES.csv` | `analysis = NoAcidBase` |
| Outcome-inclusive MI (development) | R6 `PAIRED_DIFFERENCES.csv` | `analysis = OutcomeMI_24_vs_12` |
| Nonlinear predictor effects | R6 `PAIRED_DIFFERENCES.csv` | `analysis = Spline_24_vs_12` |
| Equal-width HR/SpO2 windows | R4 `PAIRED_DIFFERENCES.csv` | `analysis = Equal_window` |
| Fixed missing-data handling | R2 `deployment_frozen_pipeline_incremental_L24.csv` | Fixed pipeline comparison |
| Intercept-only recalibration | R7 `RECALIBRATION_PAIRED.csv` | `analysis = Intercept_recalibration`, `subgroup = After_update_apparent` |
| B. No new paired blood gas | R7 `SUBGROUP_PAIRED.csv` | `analysis = New_BG_S7`, `subgroup = No_new_BG` |
| New paired blood gas | R7 `SUBGROUP_PAIRED.csv` | `analysis = New_BG_S7`, `subgroup = New_BG` |
| C. 24-h model vs. SAPS II | R3 `PAIRED_COMPARISONS.csv` | `model = M24_L24`, `comparator = SAPS_II` |
| 24-h model vs. OASIS | R3 `PAIRED_COMPARISONS.csv` | `model = M24_L24`, `comparator = OASIS` |
| 24-h model vs. SOFA | R3 `PAIRED_COMPARISONS.csv` | `model = M24_L24`, `comparator = SOFA` |

The final revised S7 and Figure 4 Panel B use the reproducible R7 intervals. The `S7_HISTORICAL` audit verifies the original point estimates at the reported precision; the historical CI seed was not retained. Do not substitute the earlier manuscript intervals or mix them with R7 output. To retrieve the six Figure 4 Panel B values from a formal run using the default paths:

```r
r7 <- file.path(Sys.getenv("COPD_RESULTS_DIR"), "R7_Final_Supporting_Analyses", "Tables")
x <- read.csv(file.path(r7, "SUBGROUP_PAIRED.csv"), stringsAsFactors = FALSE)
b <- subset(x, dataset == "eICU-CRD" & analysis == "New_BG_S7" &
              metric %in% c("Delta_AUC", "Delta_AUPRC", "Brier_reduction"))
stopifnot(nrow(b) == 6L, all(b$valid_draws == 500L))
b[, c("subgroup", "metric", "estimate", "lower_95CI", "upper_95CI")]
```

The following are historical reproduction targets, rounded to four decimal places (not hard-coded inputs to the analysis):

| Metric | No new paired blood gas (n = 1,169) | New paired blood gas (n = 943) |
| --- | --- | --- |
| Delta AUC | 0.0356 (-0.0037, 0.0734) | 0.0404 (0.0043, 0.0749) |
| Delta AUPRC | 0.0463 (0.0111, 0.0879) | 0.0826 (0.0026, 0.1369) |
| Brier score reduction | 0.0043 (0.0017, 0.0072) | 0.0069 (0.0013, 0.0118) |

All three between-subgroup differences in each database retain intervals containing zero. These exploratory comparisons do not establish equivalence or a differential causal effect of obtaining additional blood gases.

## 7. Model parameters and prediction reproducibility

See [Models/README.md](Models/README.md) for the model-specific predictor names, units, equations, complete parameter files, and checksums. The primary MI coefficients do not by themselves provide a patient-level missing-data procedure. Reproduce cohort-level MI using R2. The deterministic fill rules and missingness indicators apply only to the separately fitted exploratory fixed missing-data models (S16), not to the primary MI model or the intercept-only update (S17). Copy only reviewed, permitted model-level exports to the public `Models/` directory. Do not copy the entire R2 local `Models/` directory, which also contains patient-level MICE and fitted analysis objects.

## 8. Quality control, checkpoints and troubleshooting

- Inspect a fresh `R00_PASS.txt`, `R0_PASS.txt`, and `R1_PASS.txt` at their respective stages. For formal R2-R7, inspect the fresh `*_COMPLETE.txt` and the applicable `*_PASS.txt` or `*_REVIEW.txt` (R3 uses PASS/COMPLETE). A REVIEW can indicate a completed computation requiring review, not an automatically acceptable result. The downstream R2 status guards accept a formal R2 PASS or REVIEW with completion and no failed/smoke marker; investigate and resolve the reason for a REVIEW before reporting results.
- A FAILED marker, missing completion marker, incompatible file hash, or interrupted run must not be treated as a successful reproduction. Check `QC_CHECKS`, partial QC/failure reports when produced, MI logged events, bootstrap replay/finite-draw checks, and runtime records. Do not use stale workbooks or manually edit markers to bypass the guards.
- `*_RESTART_CHECKPOINTS = "0"` permits compatible resumption; `"1"` resets the corresponding checkpoint directory. Use a new output directory for changed inputs, code, platform, or settings. Do not combine checkpoints from different analysis modes or original revision and public versions. Do not edit saved run signatures or disable integrity checks. Preserve the formal R2 output (including the four MICE objects) until the dependent analyses are complete.
- If R00/R0 fails a schema, count, matching, range or provenance check, review the SQL exports, source mappings, data types and full-precision fields. Investigate any discrepancies with historical reference workbooks. Never filter or change patient records merely to reproduce locked counts or target values. The study-specific QC targets are not a universal dataset interface for other cohorts.
- If R2 fails the engine reference or generated-expression check, verify that the distributed `R2_engine.R` is unchanged and that R and the required packages are compatible. If R4-R7 fail an engine or environment check, ensure their formal R2 input points to the output of the same verified run, not the source file or smoke output.
- If results differ despite successful execution, compare raw input hashes, row order, derived-table inputs, R/package versions, RNG settings and full-precision output before examining rounded values. Preserve the original paired-resampling and interval definitions. Internal optimism-corrected point estimates, apparent subgroup estimates, fixed-prediction bootstrap intervals, and repeated-MI intervals are not interchangeable.

The study team has checked the released SQL and R code against its own local data and analysis results. A PASS marker documents implemented computational checks, not independent validation of a different database environment or proof of clinical usefulness.

## 9. Data governance

All input workbooks, SQL exports, RDS/MICE objects, patient-level predictions, intermediate analysis bundles, checkpoints, individual identifiers, and generated result archives must remain private. Treat generated workbooks, audit records and plotting data as private by default; some may contain individual-level or disclosure-sensitive information. Share only outputs permitted under the applicable PhysioNet data-use agreements and institutional requirements, after disclosure review. Review staged Git files even when `.gitignore` is present. The public model parameters and code are provided for research reproducibility and do not establish real-time data availability or prospective clinical validity.
