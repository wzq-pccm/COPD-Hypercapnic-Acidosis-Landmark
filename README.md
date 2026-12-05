# COPD hypercapnic acidosis: paired landmark analysis

Reproducibility code for the study:

> **Comparative prognostic performance of later versus earlier clinical information in ICU patients with COPD and documented hypercapnic acidosis: a paired landmark analysis with external validation**
>
> Zeqiang Wang, Lingjia Chen, Jiangchuan Chen, and Jianlong Tan

This repository contains the SQL extraction scripts, R statistical analysis scripts, and fitted model parameters for the revised study. It is intended for research reproducibility, not clinical decision-making. No individual patient records are distributed with the code.

## Study design

This retrospective prognostic modeling study compares the information obtained by 12 and 24 hours after ICU admission in patients with COPD and documented hypercapnic acidosis. Both models are developed and evaluated in the **same 24-hour landmark cohort**, with the same outcome: **28-day post-landmark in-hospital mortality**. The 12-hour model is not a model evaluated at a 12-hour landmark.

| Dataset | Role | Landmark cohort, n | Outcome events, n (%) |
| --- | --- | ---: | ---: |
| MIMIC-IV v3.1 | Development and internal validation | 1,009 | 201 (19.9%) |
| eICU-CRD v2.0 | External validation | 2,112 | 249 (11.8%) |

The primary models (`M12_L24` and `M24_L24`) use the same ten predictor domains: age, sex, pH, PaCO2, heart rate, respiratory rate, SpO2, Glasgow Coma Scale (GCS), blood urea nitrogen (BUN), and invasive mechanical ventilation (IMV). Measurement windows and source definitions are database-specific and are implemented in the SQL scripts. The two information cutoffs are compared using ridge logistic regression, outcome-excluded multiple imputation, bootstrap optimism correction, and external hospital-cluster bootstrap resampling. Supporting analyses evaluate robustness to missing-data handling, predictor exclusion, observation-window width, nonlinear effects, clinical trajectories, conventional ICU severity scores, subgroup definitions, and other prespecified or revision-stage analysis choices.

The study uses retrospectively documented information. Recorded observation or entry times, reconstructed treatment intervals, and first-day severity scores do not establish real-time availability. Arterial blood-gas origin cannot be independently verified for the eICU-CRD paired records. The prediction models have not been established as prospectively validated clinical deployment tools.

## Repository structure

```text
COPD-Hypercapnic-Acidosis-Landmark/
|-- MIMIC_SQL/                         # 11 MIMIC-IV extraction modules
|-- eICU_SQL/                          # 11 eICU-CRD extraction modules
|-- R/
|   |-- R00_Import_and_Assemble_SQL_Exports.R
|   |-- R0_Data_Preparation_QC_Public.R
|   |-- R1_Clinical_Characteristics_Source_QC.R
|   |-- R2_Primary_Model_Reproduction.R
|   |-- R2_engine.R                    # Shared statistical engine; do not run separately
|   |-- R3_Severity_Score_Benchmarks.R
|   |-- R4_Equal_Window_and_Predictor_Ablation.R
|   |-- R5_Clinical_Trajectory.R
|   |-- R6_MI_and_Nonlinearity.R
|   `-- R7_Final_Supporting_Analyses.R
|-- Models/
|   |-- R2_complete_model_parameters.csv
|   |-- deployment_frozen_coefficients_L24.csv
|   |-- deployment_frozen_imputation_rules_L24.csv
|   |-- deployment_frozen_standardization_lambda_L24.csv
|   `-- README.md
|-- README.md
|-- SQL_Code_Guide.md
|-- R_Analysis_Guide.md
|-- .gitignore
`-- LICENSE
```

The release comprises 22 SQL scripts and 9 numbered R analysis/staging scripts, plus one shared R engine. See [SQL Code Guide](SQL_Code_Guide.md), [R Analysis Guide](R_Analysis_Guide.md), and [model parameter documentation](Models/README.md) for implementation details. Local inputs and results are intentionally excluded from the public repository.

## 1. Data access and database preparation

Obtain access to the exact database releases used in the study through PhysioNet:

- [MIMIC-IV v3.1](https://physionet.org/content/mimiciv/3.1/)
- [eICU Collaborative Research Database v2.0](https://physionet.org/content/eicu-crd/2.0/)

Complete the required credentialing, training, and data-use agreement procedures before accessing these resources. Load the databases into PostgreSQL using the applicable database setup instructions. The public scripts are extraction queries, not database installation scripts.

**Database-specific prerequisites.** The scripts preserve the study's original source definitions and derived-table interfaces. A default database import may not contain every required column or derived relation.

- MIMIC-IV: the `mimiciv_hosp`, `mimiciv_icu`, and `mimiciv_derived` schemas must be available. Install compatible MIMIC-IV derived concepts (for example, blood gases, vital signs, laboratory variables, ventilation, vasoactive agents, and first-day severity scores). The required relations and columns are listed in the SQL headers and SQL Code Guide. The exact upstream concept-build revision has not been independently established here; verify compatibility with the study extraction and QC targets.
- eICU-CRD: the `eicu_crd` schema must be available. The historical study import includes `lab.labnameid` (`100090` = pH and `100086` = PaCO2) and `medication.drugnameid` (the historical vasopressor identifier list retained in the SQL). These are local import dependencies, not guaranteed fields or mappings in every standard eICU installation. Prepare and verify equivalent mappings before running the queries; do not infer identifier equivalence from the numeric codes alone. The direct COPD ICD inclusion predicate uses ICD-9-CM `491.20`, `491.21` and ICD-10-CM `J44.9`, `J44.1`, without requiring a separate diagnosis dictionary.
- eICU severity-score module 08 additionally requires `eicu_crd_derived.sapsii`, `eicu_crd_derived.sofa`, and `eicu_crd_derived.pivoted_oasis` with compatible first-day inputs. SAPS II and full six-component SOFA are reconstructed in module 08; the existing OASIS total is retained. The upstream input derivations and their timing are not recreated by R.

The complete historical local dictionary construction and upstream derived-table build scripts are not part of these 22 extraction modules. If they are unavailable in a new installation, obtain or verify compatible source mappings and derived inputs before claiming full reproduction from the database releases. The SQL Code Guide and module headers document the available requirements; the original data-use terms still apply.

## 2. Software environment

The analysis uses PostgreSQL and R. The historical formal R2 analysis recorded R **4.6.0** and the following R package versions:

| Package | Version |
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

Install the required packages and dependencies before running the scripts. For exact historical reproduction, use the recorded versions where possible, not automatic package upgrades. The scripts do not install or upgrade R packages. The scripts record runtime/package information and check compatibility with upstream analysis objects. Differences in package versions, platforms, database derivations, or patient ordering can affect numerical results even with fixed seeds.

## 3. Extract and prepare the local data

### Option A: Re-extract from SQL (recommended for independent reproduction)

Run modules 01-11 for each database. Execute each complete module in one PostgreSQL session, including its temporary-table setup and final query. Export the intended final patient-level result set, with all rows and original column names, to a private local directory. Do not concatenate the module results in Excel or join them by row number.

Use the following export basenames for each database prefix (`MIMIC` or `EICU`):

| SQL module | Contents | Export suffix |
| --- | --- | --- |
| 01 | Primary landmark cohort, predictors and outcome | `-01` |
| 02 | Respiratory and circulatory support | `-02` |
| 03 | GCS | `-03` |
| 04 | Charlson comorbidity index (historical definition) | `-04` |
| 05 | Demographics | `-05` |
| 06 | Index-cohort blood-gas availability | `-06` |
| 07 (A) | Equal-width observation windows | `-A` |
| 08 (B) | Severity scores | `-B` |
| 09 (C) | Diagnosis and cohort flow QC | `-C` |
| 10 (D) | GCS and intubation QC | `-D` |
| 11 (E) | Treatment and source QC | `-E` |

For example, export `MIMIC-01.csv` through `MIMIC-06.csv`, `MIMIC-A.csv` through `MIMIC-E.csv`, and the analogous 11 `EICU` files. Modules 07-11 can alternatively use the numbered suffixes `-07` through `-11`. Provide exactly one accepted file per module; do not supply both lettered and numbered copies of the same result.

R00 accepts UTF-8 CSV (comma-delimited, properly quoted) or single-sheet XLSX in SQL mode. Preserve identifiers as text, original header names, ISO timestamp text, missing values, and full numeric precision. Do not open and resave CSV exports in Excel before import. Do not apply additional rounding, filtering, or missing-value substitution.

R00 reconstructs the original integrated 24-hour tables from modules 01-05, using patient/stay identifiers and explicit column mapping. Module 06 and modules A-E remain separate until R0. No manual merge is necessary. R00 checks the expected schema and cohort counts; R0 subsequently checks cross-module agreement. For a new extract, preserve SQL-01 row order unless a complete historical reference is supplied.

### Option B: Use the historical 14-workbook analysis inputs

For authorized researchers who already possess the historical study inputs, R00 supports `legacy` mode. For each database, place these seven single-sheet XLSX workbooks in the input directory:

- `<DB>-24.xlsx`: previously merged primary 24-hour cohort.
- `<DB>-06.xlsx`: full selected index cohort used for the blood-gas availability comparison.
- `<DB>-A.xlsx` through `<DB>-E.xlsx`: five separate revision-stage exports.

The original four Chinese-named workbooks are also recognized by R00. A-E do not require manual merging. Legacy mode copies the original workbooks into the standardized prepared-data directory without changing their bytes or patient order. Historical input files are **not** supplied by this repository and must not be shared publicly.

### Expected input dimensions

The following are study-snapshot QC targets, not instructions to force matching sample sizes or modify data:

| Prepared workbook suffix | MIMIC rows x columns | eICU rows x columns |
| --- | ---: | ---: |
| `-24.xlsx` | 1,009 x 107 | 2,112 x 94 |
| `-06.xlsx` | 9,111 x 64 | 9,868 x 98 |
| `-A.xlsx` | 1,009 x 7 | 2,112 x 7 |
| `-B.xlsx` | 1,009 x 60 | 2,112 x 168 |
| `-C.xlsx` | 1,009 x 59 | 2,112 x 170 |
| `-D.xlsx` | 1,009 x 87 | 2,112 x 215 |
| `-E.xlsx` | 1,009 x 502 | 2,112 x 606 |

If any source or QC target differs, investigate the extraction, local mappings, cohort rules, and input formatting. Do not edit patient records merely to satisfy a QC check.

## 4. Run the R analysis

Run from the repository root in R or RStudio. Use separate, nonnested input, reference (if any), and prepared-data directories. The following example uses the default local private directories and SQL mode:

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

For the existing historical 14 workbooks, set `COPD_INPUT_MODE = "legacy"` instead and point `COPD_INPUT_DIR` to their location. Do not mix the modes. In SQL mode, an optional `COPD_REFERENCE_DIR` pointing to a separate directory containing all 14 authorized historical workbooks enables patient-level alignment, field-by-field comparison, and preservation of historical row order. It is not required for the standard SQL workflow. Without that reference, identity to the historical patient order and individual values is not established by R00 alone.

Execute the following two scripts first, one at a time. Confirm a fresh `R00_PASS.txt` under `data_private/prepared/` and a fresh `R0_PASS.txt` under `results_private/R0_Data_QC/` before continuing.

```r
source(file.path(root, "R", "R00_Import_and_Assemble_SQL_Exports.R"), encoding = "UTF-8")
source(file.path(root, "R", "R0_Data_Preparation_QC_Public.R"), encoding = "UTF-8")
```

R0 creates the two primary master datasets and the two index-cohort blood-gas availability datasets (`MIMIC_master.rds`, `EICU_master.rds`, `MIMIC_S2.rds`, `EICU_S2.rds`). They remain private. R1-R7 consume the validated local outputs rather than reading or merging the original workbooks again.

Set formal run modes explicitly. The worker count may be adjusted to available computing resources. The example uses two workers and leaves compatible checkpoint resumption enabled.

```r
Sys.setenv(
  COPD_R2_MODE = "final", COPD_R4_MODE = "final",
  COPD_R5_MODE = "final", COPD_R6_MODE = "final",
  COPD_R7_MODE = "final",
  COPD_R2_WORKERS = "2", COPD_R4_WORKERS = "2",
  COPD_R5_WORKERS = "2", COPD_R6_WORKERS = "2",
  COPD_R7_WORKERS = "2",
  COPD_R2_RESTART_CHECKPOINTS = "0",
  COPD_R4_RESTART_CHECKPOINTS = "0",
  COPD_R5_RESTART_CHECKPOINTS = "0",
  COPD_R6_RESTART_CHECKPOINTS = "0",
  COPD_R7_RESTART_CHECKPOINTS = "0"
)
```

Run each script below as a separate step and review its current QC/status report before advancing. R3-R7 require formal R2 outputs; `R2_engine.R` must be present in `R/` but is not a separate analysis step. R2 generates and verifies the shared engine for its downstream analyses. R3-R7 do not require one another's results.

```r
source(file.path(root, "R", "R1_Clinical_Characteristics_Source_QC.R"), encoding = "UTF-8")
source(file.path(root, "R", "R2_Primary_Model_Reproduction.R"), encoding = "UTF-8")
source(file.path(root, "R", "R3_Severity_Score_Benchmarks.R"), encoding = "UTF-8")
source(file.path(root, "R", "R4_Equal_Window_and_Predictor_Ablation.R"), encoding = "UTF-8")
source(file.path(root, "R", "R5_Clinical_Trajectory.R"), encoding = "UTF-8")
source(file.path(root, "R", "R6_MI_and_Nonlinearity.R"), encoding = "UTF-8")
source(file.path(root, "R", "R7_Final_Supporting_Analyses.R"), encoding = "UTF-8")
```

### Formal analyses and reproducibility checks

The primary analysis uses 20 imputations, 10 MICE iterations, five PMM donors, ridge logistic regression (alpha = 0), and 10-fold cross-validation with `lambda.min`. Internal validation uses 200 patient-level bootstrap resamples; external validation uses 500 hospital-cluster bootstrap resamples. The primary seed is `20260724` with L'Ecuyer-CMRG. Supporting modules retain their original analysis-specific seeds, resampling, and prediction rules; not every analysis repeats imputation or fitting. R7 includes fixed-prediction subgroup analyses and decision curve analysis (200 internal and 1,000 external resamples for DCA). Consult the analysis scripts and the supplementary methods for the distinctions.

R2 and R4-R6 provide optional reduced `smoke` modes. Smoke results are separated from formal results and must never be used for manuscript reporting; the R4-R6 smoke tests still require formal R2 outputs. R7 supports formal mode only. Formal runs can be computationally intensive. Checkpoints may be resumed only under matching inputs and settings; use a fresh output directory when changing the code or environment, rather than reusing incompatible historical checkpoints.

Inspect fresh `*_PASS.txt`, `*_COMPLETE.txt` (where generated), any `*_REVIEW.txt` or `*_FAILED.txt`, QC workbooks, and runtime records. A completed run or PASS marker indicates that the implemented computation/QC checks have passed; it does not establish statistical superiority, clinical validity, or an independent reproduction in a different environment. Do not use stale outputs after a failed run. The study team has checked the released code against its local study data and results; reproduction in a new database import requires the preparation and checks above.

## 5. Analysis modules and manuscript results

Default output directories are under `results_private/`. R1-R7 generate result workbooks and, where implemented, CSV tables, audit records, and other intermediate artifacts. These outputs provide the numerical results; the exact manuscript table and figure layout is not recreated by the public code.

| Module | Analysis | Main results / output folder |
| --- | --- | --- |
| R00 | Input validation and assembly | `data_private/prepared/`; manifests and alignment QC |
| R0 | Cross-module merge and study QC | `R0_Data_QC/`; `R0_QC.xlsx` and private RDS inputs |
| R1 | Clinical characteristics, flow and source audits | `R1_Clinical_QC/`; Table 1, Figure 1, Tables S2-S4, S8-S9, S18 |
| R2 | Primary prediction models, validation, calibration and fixed missing-data handling | `R2_Primary_Model/`; Table 2, Figures 2-3, Figure S1, Tables S5 and S16, model parameters |
| R3 | SAPS II, OASIS and full SOFA benchmarks | `R3_Severity_Scores/`; Table S10 |
| R4 | Complete-case, predictor-ablation and equal-width window analyses | `R4_Equal_Window_Ablation/`; Tables S6 and S15 |
| R5 | Clinical trajectory model | `R5_Clinical_Trajectory/`; Table S11 |
| R6 | Outcome-inclusive development MI and nonlinear predictor effects | `R6_MI_and_Nonlinearity/`; Tables S13 and S14 |
| R7 | Blood-gas and diagnostic subgroups, IMV timing proxy, recalibration, DCA and discharge sensitivity | `R7_Final_Supporting_Analyses/`; Tables S7, S12 and S17, Figure 5, additional supporting analyses |

Supplementary Table S1 documents the variable definitions implemented in the SQL and R scripts. Figure 4 summarizes paired performance results from the primary and supporting analyses (R2, R3, R4, R6, and R7). For the final Table S7 and Figure 4 Panel B, use R7's documented `New_BG_S7` subgroup outputs (`SUBGROUP_PERFORMANCE`, `SUBGROUP_PAIRED`, and `SUBGROUP_CONTRASTS`), rather than the earlier historical CI values. The original point estimates are retained at reported precision; the updated intervals use the reproducible R7 resampling specification. Do not mix the two CI versions.

The scripts produce the values needed for the figures, including cohort-flow counts, ROC and calibration curve data, paired performance differences, and decision-curve net benefit. The figure-specific typesetting scripts are not included because they do not define additional statistical analyses. Keep generated patient-level and intermediate plotting data private unless disclosure is permitted.

## 6. Model parameters

The [Models directory](Models/README.md) contains the model-level parameter exports from the formal R2 analysis:

| File | Contents |
| --- | --- |
| `R2_complete_model_parameters.csv` | 440 records: 40 primary fits (20 per information cutoff), each with 10 predictor coefficients and an intercept; includes preprocessing and ridge parameters |
| `deployment_frozen_coefficients_L24.csv` | 32 coefficient records for the two separately fitted fixed missing-data handling models |
| `deployment_frozen_imputation_rules_L24.csv` | 20 deterministic fill-rule records |
| `deployment_frozen_standardization_lambda_L24.csv` | 30 standardization and lambda records |

The primary MI predictions average probabilities across development-imputation-specific models and completed evaluation datasets. Do not substitute an averaged regression equation for this procedure. The coefficients alone do not implement primary MI for an individual with missing predictors. The fixed missing-data handling models use a different, separately fitted pipeline with deterministic fills and missingness indicators; they are exploratory models, not the primary MI models. See the Models README for equations, predictor names, units, coding, missing-data rules, and file integrity information.

## 7. Data governance and responsible use

No patient-level datasets, patient identifiers, individual predictions, imputed datasets, MICE objects, or bootstrap checkpoints are distributed in this repository. Keep all local input and prepared files in `data_private/`, and generated results in `results_private/` (or another protected location outside the repository). Do not commit credentials, logs containing identifiers, database dumps, or private results archives. A `.gitignore` is a safeguard, not a substitute for reviewing staged files before publication.

Any sharing of model parameters, aggregate results, or other derived artifacts must comply with the applicable database data-use agreements and institutional disclosure requirements. The repository's code license does not grant access to MIMIC-IV or eICU-CRD, override their data-use restrictions, or authorize redistribution of individual-level data. See `LICENSE` for the repository's code license. These research models are not intended to replace clinical assessment or to be used as validated bedside decision tools.

## Citation

If using this repository, cite the associated study and the original MIMIC-IV and eICU-CRD database publications/releases. Use the exact dataset versions listed above. The manuscript citation is identified by the title and authors at the top of this README; final journal citation details and DOI should be added once available. No publication DOI is asserted here.
