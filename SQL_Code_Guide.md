# SQL Code Guide

[Repository overview](README.md) | [R analysis guide](R_Analysis_Guide.md) | [Model parameters](Models/README.md)

This guide accompanies the 22 PostgreSQL extraction modules for the study **Comparative prognostic performance of later versus earlier clinical information in ICU patients with COPD and documented hypercapnic acidosis: a paired landmark analysis with external validation**. It describes how to prepare the source environment, run the extraction scripts, and export the results for R00 and R0. The executable SQL and the locked analysis definitions are the authoritative implementation; this guide does not introduce new eligibility criteria or analytical rules.

## 1. Database environment and access

Obtain authorized access to the study database releases through PhysioNet:

- [MIMIC-IV v3.1](https://physionet.org/content/mimiciv/3.1/) for model development and internal validation.
- [eICU-CRD v2.0](https://physionet.org/content/eicu-crd/2.0/) for external validation.

Load the databases in PostgreSQL. The scripts use schema-qualified source relations and session-local intermediate tables. They are extraction scripts, not database installation or derived-concept generation scripts. The connection must have permission to read the necessary source relations and create temporary tables. Do not run the extraction against a different database release and assume equivalence. Record the PostgreSQL version, database releases, local schema and concept-build versions, and any import adaptations in a private run log.

### 1.1 MIMIC-IV prerequisites

The required schemas are `mimiciv_hosp`, `mimiciv_icu`, and `mimiciv_derived`. The derived tables must already exist and contain the columns used by the extraction. The historical upstream concept-build revision was not recorded in the supplied SQL. The [MIT-LCP MIMIC code repository](https://github.com/MIT-LCP/mimic-code) is a reference for the upstream concepts, not a claim that its current revision is identical to the study environment. Verify and document the local derived-concept implementation before reproducing the analysis. Section 7 lists all directly referenced source relations by module.

### 1.2 eICU-CRD prerequisites and historical local mappings

The required source schema is `eicu_crd`. Module 08 also reads `eicu_crd_derived.sapsii`, `eicu_crd_derived.sofa`, and `eicu_crd_derived.pivoted_oasis`. Compatible first-day input variables and component points must be available. These upstream derived relations are **not constructed** by the supplied SQL or R scripts.

The historical study import additionally contains these local identifier fields:

| Relation and field | Historical use | Modules |
| --- | --- | --- |
| `eicu_crd.lab.labnameid` | `100090` = pH; `100086` = PaCO2. The field is used to identify paired blood gases. | 01-11 |
| `eicu_crd.medication.drugnameid` | Historical vasopressor identification and legacy/source comparisons. | 02, 06, 11 |

These columns and numeric mappings are not guaranteed in a standard eICU import. Their values are study-import conventions, not universal eICU drug or laboratory identifiers. If the columns are absent or the mappings differ, establish an equivalent, verified local representation before execution. The complete historical dictionary construction and derived-table build scripts are not included. Do not simply assign identifiers to guessed drug or laboratory names or change the study's treatment definitions to force the QC counts.

After confirming that the local columns exist, an authorized user can inspect aggregate name-to-ID frequencies locally. For example:

```sql
SELECT labnameid, labname, COUNT(*) AS n
FROM eicu_crd.lab
WHERE labnameid IN (100090, 100086)
GROUP BY labnameid, labname
ORDER BY labnameid, n DESC, labname;
```

For the legacy vasopressor identifiers, use the exact list in modules 02 and 06 (the same historical identifier-based definition is audited in module 11). Inspect `medication.drugnameid` and `medication.drugname` against the local mapping. The revised descriptive vasopressor indicator in module 11 uses explicit drug-name and source-validity rules; that newer definition does not replace the legacy extraction. All mapping checks and intermediate files must remain local unless disclosure is permitted.

No separate COPD diagnosis dictionary is queried by the public eICU modules. The harmonized eICU eligibility predicate is the direct, token-bounded, case-insensitive ICD matching used in the revision:

```sql
WHERE COALESCE(dia.icd9code, '')
      ~* E'(^|[^0-9A-Z])(491\\.20|J44\\.9|491\\.21|J44\\.1)([^0-9A-Z]|$)'
```

The four codes are ICD-9-CM `491.20`, `491.21` and ICD-10-CM `J44.9`, `J44.1`. Matching is at `patientunitstayid` level. Do not extend this eligibility list to the additional diagnosis groups used for descriptive subgroup analysis in module 09.

## 2. Study cohort and timing conventions

Both models predict the same **28-day post-landmark in-hospital mortality** outcome in the common **24-hour landmark cohort**. The 12-hour and 24-hour information cutoffs are not two different prediction landmarks. Module 01 defines the primary extraction; modules 02-05 and 07-11 independently reconstruct the same eligible stays. Module 06 intentionally uses the broader index cohort, before blood-gas and landmark exclusions.

### 2.1 Database-specific cohort construction

- MIMIC-IV identifies COPD-related hospital admissions using the historical undotted ICD codes in module 01: ICD-9-CM `49120`, `49121`, `49122`, `4918`, `4919`, `4928`, `496`; ICD-10-CM `J440`, `J441`, `J448`, `J449`, `J430`, `J431`, `J432`, `J438`, `J439`. The original index-stay and age definitions are retained.
- eICU-CRD uses the four direct ICD codes specified in section 1.2, with the historical age fallback and index-stay selection. The database-specific COPD definitions are not identical; do not harmonize them by silently expanding or narrowing either list.
- The early blood-gas window is ICU admission minus 12 hours through plus 6 hours (inclusive). Select the complete pH/PaCO2 pair closest to ICU admission, using the earlier record if equally distant, and then apply `pH < 7.35` and `PaCO2 > 45 mmHg`. Do not select the most acidotic measurement or apply the thresholds before the nearest-pair selection.
- MIMIC-IV restricts eligibility and predictor blood gases to records explicitly labeled arterial (`ART.`). eICU-CRD pairs laboratory results at the same `labresultoffset`; arterial origin cannot be independently verified. The historical ABG aliases in eICU do not establish arterial origin.
- The common landmark uses the original database-specific survival, hospitalization and ICU-stay rules. In eICU the historical null-offset convention and handling of unknown hospital discharge status are retained; the 22 unknown statuses are classified as non-events in the primary outcome and assessed separately in R7. The primary outcome is not all-cause or postdischarge mortality.

### 2.2 Primary information windows

| Predictor domain | Earlier information (12 h) | Later information (24 h) | Primary module |
| --- | --- | --- | --- |
| Age and sex | Fixed baseline information | Same | 01 |
| pH and PaCO2 | Latest eligible complete pair by 12 h | Latest eligible complete pair by 24 h | 01 |
| Heart rate and SpO2 | Median in (6, 12] h | Median in (12, 24] h | 01 |
| Respiratory rate | Latest valid value through 12 h from ICU admission | Latest valid value through 24 h from ICU admission | 01 |
| BUN | Latest eligible value in [-6, 12] h | Latest eligible value in [-6, 24] h | 01 |
| GCS | Latest valid GCS from ICU admission through 12 h | Latest valid GCS from ICU admission through 24 h | 03 |
| IMV | Documented status at 12 h | Documented status at 24 h | 02 |

See the executable modules for exact source filters, validity ranges, record ordering, handling of duplicates and interval endpoints. MIMIC uses retrospective chart times and eICU uses offsets in minutes relative to ICU admission. The scripts do not certify real-time clinical availability. A carried-forward paired blood gas is not evidence of physiological stability. The earlier and later HR/SpO2 windows have different widths; module 07 provides the equal-width sensitivity analysis without changing primary variables.

## 3. Module index and exact export contract

Run each module in its entirety in a single database session. The scripts are standalone with respect to earlier extraction modules; running them in numerical order is recommended for review, not a dependency on another module's temporary tables. Do not run only a final `SELECT` in a new connection. Use stop-on-error execution, ensure sufficient local resources, and export the intended final result set (not a diagnostic or intermediate query). Do not change source tables, selection logic or aliases to resolve an error. Keep the original scripts unchanged and record any environment-specific adaptation separately.

Use **one file per module**, named as shown below, with either `.csv` or `.xlsx`. Lettered export names for modules 07-11 retain the original revision A-E interface. R00 also accepts numbered alternatives `-07` through `-11`; do not supply both versions.

| Module | MIMIC-IV script | eICU-CRD script | Export suffix | Purpose |
| --- | --- | --- | --- | --- |
| 01 | [`01_MIMIC_Primary_Landmark_and_Predictors.sql`](MIMIC_SQL/01_MIMIC_Primary_Landmark_and_Predictors.sql) | [`01_EICU_Primary_Landmark_and_Predictors.sql`](eICU_SQL/01_EICU_Primary_Landmark_and_Predictors.sql) | `-01` | Primary cohort, outcomes, paired predictor extraction |
| 02 | [`02_MIMIC_Respiratory_and_Circulatory_Support.sql`](MIMIC_SQL/02_MIMIC_Respiratory_and_Circulatory_Support.sql) | [`02_EICU_Respiratory_and_Circulatory_Support.sql`](eICU_SQL/02_EICU_Respiratory_and_Circulatory_Support.sql) | `-02` | Respiratory and circulatory support |
| 03 | [`03_MIMIC_GCS.sql`](MIMIC_SQL/03_MIMIC_GCS.sql) | [`03_EICU_GCS.sql`](eICU_SQL/03_EICU_GCS.sql) | `-03` | Primary GCS extraction |
| 04 | [`04_MIMIC_Charlson_Comorbidity_Index.sql`](MIMIC_SQL/04_MIMIC_Charlson_Comorbidity_Index.sql) | [`04_EICU_Charlson_Comorbidity_Index.sql`](eICU_SQL/04_EICU_Charlson_Comorbidity_Index.sql) | `-04` | Historical age-adjusted CCI |
| 05 | [`05_MIMIC_Demographics.sql`](MIMIC_SQL/05_MIMIC_Demographics.sql) | [`05_EICU_Demographics.sql`](eICU_SQL/05_EICU_Demographics.sql) | `-05` | Landmark-aligned demographic extraction |
| 06 | [`06_MIMIC_Blood_Gas_Availability.sql`](MIMIC_SQL/06_MIMIC_Blood_Gas_Availability.sql) | [`06_EICU_Blood_Gas_Availability.sql`](eICU_SQL/06_EICU_Blood_Gas_Availability.sql) | `-06` | Index-cohort blood-gas availability (S2) |
| 07 | [`07_MIMIC_Equal_Window.sql`](MIMIC_SQL/07_MIMIC_Equal_Window.sql) | [`07_EICU_Equal_Window.sql`](eICU_SQL/07_EICU_Equal_Window.sql) | `-A` | Equal-width HR/SpO2 windows (S15) |
| 08 | [`08_MIMIC_Severity_Scores.sql`](MIMIC_SQL/08_MIMIC_Severity_Scores.sql) | [`08_EICU_Severity_Scores.sql`](eICU_SQL/08_EICU_Severity_Scores.sql) | `-B` | First-day severity score benchmarks (S10) |
| 09 | [`09_MIMIC_Diagnosis_and_Flow_QC.sql`](MIMIC_SQL/09_MIMIC_Diagnosis_and_Flow_QC.sql) | [`09_EICU_Diagnosis_and_Flow_QC.sql`](eICU_SQL/09_EICU_Diagnosis_and_Flow_QC.sql) | `-C` | Diagnosis composition and cohort flow (Figure 1, S8, S12) |
| 10 | [`10_MIMIC_GCS_and_Intubation_QC.sql`](MIMIC_SQL/10_MIMIC_GCS_and_Intubation_QC.sql) | [`10_EICU_GCS_and_Intubation_QC.sql`](eICU_SQL/10_EICU_GCS_and_Intubation_QC.sql) | `-D` | GCS and intubation source audit (S3) |
| 11 | [`11_MIMIC_Treatment_and_Source_QC.sql`](MIMIC_SQL/11_MIMIC_Treatment_and_Source_QC.sql) | [`11_EICU_Treatment_and_Source_QC.sql`](eICU_SQL/11_EICU_Treatment_and_Source_QC.sql) | `-E` | Revised treatment evidence, lactate, sedation and timing QC (Table 1, S2, S3, S9) |

### Expected dimensions of the unmerged SQL exports

| Module | MIMIC export basename | MIMIC rows x columns | eICU export basename | eICU rows x columns |
| --- | --- | ---: | --- | ---: |
| 01 | `MIMIC-01` | 1,009 x 67 | `EICU-01` | 2,112 x 63 |
| 02 | `MIMIC-02` | 1,009 x 40 | `EICU-02` | 2,112 x 32 |
| 03 | `MIMIC-03` | 1,009 x 9 | `EICU-03` | 2,112 x 6 |
| 04 | `MIMIC-04` | 1,009 x 4 | `EICU-04` | 2,112 x 2 |
| 05 | `MIMIC-05` | 1,009 x 11 | `EICU-05` | 2,112 x 15 |
| 06 | `MIMIC-06` | 9,111 x 64 | `EICU-06` | 9,868 x 98 |
| 07 | `MIMIC-A` | 1,009 x 7 | `EICU-A` | 2,112 x 7 |
| 08 | `MIMIC-B` | 1,009 x 60 | `EICU-B` | 2,112 x 168 |
| 09 | `MIMIC-C` | 1,009 x 59 | `EICU-C` | 2,112 x 170 |
| 10 | `MIMIC-D` | 1,009 x 87 | `EICU-D` | 2,112 x 215 |
| 11 | `MIMIC-E` | 1,009 x 502 | `EICU-E` | 2,112 x 606 |

These are study-snapshot reference dimensions, not instructions to force cohort counts. Modules 01-05 are not yet the original integrated analysis datasets. The extra columns in modules 02-05 include identifiers and source/QC fields; R00 appends only those needed in the historical merged schema. Preserve **all** original output fields and rows in the raw export, even when only a subset is subsequently merged. The complete field schemas for the 14 R0 inputs are encoded in R00 and R0; the module `SELECT` lists define the original SQL output columns.

### Export settings

Use a private directory, for example `data_private/input/`. Export a header row with the original column aliases, all rows (disable client row limits), and full numeric precision. UTF-8 comma-delimited CSV with normal CSV quoting or a single-sheet XLSX workbook is accepted by R00 in SQL mode. Preserve IDs, ICD codes and timestamp strings as text; preserve nulls as missing, not zero. Do not use a spreadsheet to resave raw CSVs, since this may coerce dates, IDs and diagnosis codes. Keep the module 01 ordering; R00 can align to a complete authorized historical reference if available. Do not join tables by row number.

## 4. Module-specific interpretation and downstream use

### 01-05: Rebuild the primary integrated data

- **01:** Defines the eligible risk set, primary outcome (`death_28d_after_landmark`), baseline predictors, pH/PaCO2 pairs, HR, RR, SpO2, BUN, and blood-gas process/trajectory fields. The primary GCS and IMV predictors are extracted separately. Other outcome fields are historical or audit fields, not the primary endpoint.
- **02:** Supplies primary `imv_status_12h` and `imv_status_24h`, along with respiratory/circulatory support fields and the legacy NIV and vasopressor indicators. Preserve the historical ventilation/infusion interval logic in MIMIC and the respiratory-support hierarchy in eICU. Retain eICU `hospitalid` for external hospital-cluster bootstrap. Legacy NIV and vasopressor fields are needed for cross-checks but are not the final revised descriptive indicators or primary predictors.
- **03:** Supplies `gcs_last_12h` and `gcs_last_24h`. MIMIC requires all three numerical components at the same chart time. eICU prefers a valid recorded total (3-15) at a given offset, otherwise reconstructs a total from complete same-offset numerical components. Select the latest valid assessment at or before each cutoff; do not assign a default GCS or verbal score because of intubation or missing components.
- **04:** Supplies uppercase `CCI`, the study's historical age-inclusive Charlson comorbidity reconstruction. MIMIC uses admission ICD codes, eICU structured `pasthistory` paths. These are descriptive scores, not primary predictors. Equivalence to an official Charlson implementation or across databases has not been established. Do not substitute a different scoring method during reproduction.
- **05:** Supplies `race` for descriptive summaries. Both public versions align the demographic extraction to the common landmark cohort rather than the historical broad, potentially ambiguous demographic lookup. Merge only the race field; do not replace age or sex from module 01. Compare raw race and missingness by individual stay against the historical integrated data when available; matching aggregate race counts alone is insufficient.

### 06: Early paired blood-gas availability (Supplementary Table S2)

Keep this upstream population separate from the primary landmark population: 9,111 MIMIC index stays and 9,868 eICU index stays. Do not impose landmark survival, early hypercapnic acidosis or complete primary predictors on this extract. MIMIC retains both `any_strict_art_bg_available` and `complete_strict_art_pair_available`; the two definitions happen to agree in the study snapshot, and R0 checks agreement. Do not assume these flags are interchangeable in a new environment.

The original S2 extract contains historical treatment flags. The **final revised S2 NIV and vasopressor counts come from module 11's group-level aggregates**, while module 06 provides the remaining patient-level characteristics and denominators. R1 combines these sources; it does not create individual revised treatment flags for all index stays.

### 07 (A): Equal-width observation windows

The original earlier HR/SpO2 window is (6, 12] h; the later primary window is (12, 24] h. This module provides the later (18, 24] h medians (`m24_hr_median_18_24h`, `m24_spo2_median_18_24h`) and their corresponding counts (`m24_hr_n_18_24h`, `m24_spo2_n_18_24h`). All original landmark stays remain in the output. A zero count must correspond to a missing median, and the new count cannot exceed the corresponding original wider-window count. Counts refer to eligible event rows, not necessarily distinct observation times. R4 refits only the later model for this sensitivity analysis, retaining the original earlier fit.

### 08 (B): Established ICU severity scores

| Benchmark | MIMIC exported total | eICU exported total |
| --- | --- | --- |
| SAPS II | `sapsii` | `sapsii_recalculated` |
| OASIS | `oasis` | `oasis_local_total` |
| SOFA | `sofa` | `full_sofa_recalculated` |

MIMIC retains the nominal first-day totals from the derived score tables. eICU reconstructs SAPS II and complete six-organ-system SOFA using available first-day inputs and the scoring rules in the script; OASIS retains the existing local total and is checked against the component-point sum. The stored eICU local SAPS II and SOFA totals and original mortality probabilities are QC fields only. Missing component points contribute zero in total-score construction under the relevant implementation; missing points themselves remain available for QC. The presence of component points (including zero points) does not establish completeness of underlying clinical measurements.

These are retrospective first-day reference scores, not verified real-time 12-h or 24-h measures. R3 fits each score-to-risk logistic mapping in MIMIC for the study endpoint, then applies the fitted mapping unchanged in eICU. It does not use the originally published mortality probability equations.

### 09 (C): Diagnostic case mix and cohort flow

The main diagnostic subgroup is explicit acute exacerbation of COPD (AECOPD) or acute respiratory failure (ARF), based on recorded ICD codes. The additional acute COPD-with-infection and acute-on-chronic respiratory-failure flags are retained for description/QC. Do not add these additional codes to the eICU inclusion predicate. MIMIC any-position and first-listed (`seq_num = 1`) hospital diagnoses are retrospective discharge-code information. eICU retains any-position, by-24-h, primary-priority and primary-by-24-h indicators separately. Its `diagnosispriority = 'primary'` label is not equivalent to a MIMIC first-listed hospital diagnosis. Missing or unavailable diagnosis classification is not a negative clinical diagnosis. APACHE/admission diagnosis text indicators are descriptive candidates, not formal ICD-subgroup eligibility.

This module reconstructs Figure 1 counts without altering the primary cohort. Raw failure reasons may overlap; the final mutually exclusive reporting priority starts with death, then hospital departure, then ICU departure. eICU retains additional missing-offset/other categories. The repeated `flow_*` counts are **cohort-level constants**; verify agreement and read one copy, never sum across patients. R1 reports the flow and diagnosis counts; R7 evaluates diagnosis subgroups using the original fixed predictions.

### 10 (D): GCS and intubation audit

Retain the primary GCS and IMV variables from 03 and 02. Module 10 checks sources, timing, components and IMV at assessment. MIMIC can identify the explicit `No Response-ETT` verbal label; eICU has no equivalent indicator, so numeric verbal score 1 must not be equated with intubation. eICU's additional entry-restricted GCS audit requires known entry offset at or before the cutoff as well as observation offset at or before the cutoff. This is a timing proxy, not a replacement primary predictor. First-day APACHE GCS components are secondary QC only, not imputed early GCS.

### 11 (E): Integrated treatment and source audit

This final revision module retains the original GCS/IMV extraction for cross-checks and generates revised documented NIV and vasopressor evidence for Table 1 and S2. The formal descriptive fields are `niv_documented_evidence_any_0_6h` and `vaso_documented_evidence_any_0_6h`. MIMIC combines qualifying raw/upstream/derived documentation; eICU uses specific unconflicted respiratory-chart and structured treatment evidence for NIV, and eligible systemic orders or positive unconflicted infusion evidence for vasopressors. Follow the exact source-specific filters in the script. The documentation indicators do not estimate actual treatment duration, incidence or absence.

Additional fields capture selected propofol, dexmedetomidine and midazolam infusion evidence near GCS assessments, fentanyl as separate analgesic/source QC, and lactate availability. These fields do not measure sedation depth or establish complete medication exposure. They are not primary predictors. The eICU entry-restricted IMV proxy supports the R7 timing sensitivity analysis without overwriting the primary IMV predictors. The `s2_*` group-level counts are repeated on each landmark row. Read one verified copy per cohort, not a sum over landmark patients.

## 5. R00 and R0 handoff

R00 (`R/R00_Import_and_Assemble_SQL_Exports.R`) is the input staging and historical-schema reconstruction script, not a SQL executor. Use `COPD_INPUT_MODE = "sql"` for the 22 independent outputs. Use `legacy` only for the existing 14 historical XLSX files described in the [main README](README.md). Do not mix the two input modes.

| Merge source | MIMIC columns contributed | eICU columns contributed | Rule |
| --- | ---: | ---: | --- |
| 01 | 67 | 63 | All primary fields and original row order |
| 02 | 34 | 27 | Required historical support fields; shared QC fields checked, not overwritten |
| 03 | 4 | 2 | Required historical GCS fields |
| 04 | 1 | 1 | `CCI` |
| 05 | 1 | 1 | `race` only |
| Total integrated 24-h dataset | 107 | 94 | `MIMIC-24.xlsx` / `EICU-24.xlsx` |

The complete MIMIC alignment key is `subject_id`, `hadm_id`, `stay_id`. The complete eICU alignment key is `uniquepid`, `patienthealthsystemstayid`, `patientunitstayid`. eICU 04 and 05 export only the stay key needed for matching, so R00 uses `patientunitstayid` for those two merges. Require unique identifiers and identical cohort key sets for all landmark modules; do not silently discard unmatched patients or perform a many-to-many join. Module 06 has its own upstream index cohort, not the landmark key set.

R00 produces seven standard workbooks per database: `-24.xlsx`, `-06.xlsx`, and `-A.xlsx` through `-E.xlsx`. In SQL mode the optional `COPD_REFERENCE_DIR` can point to the complete separate authorized historical 14-workbook directory to align rows and compare values. Without that reference, R00 preserves SQL-01 row order, but historical patient-level or stochastic-draw identity is not established. R00 validates the input schemas, counts, IDs, and file staging; R0 performs the subsequent cross-module QC and merges A-E into the master datasets using the `a__`, `b__`, `c__`, `d__`, and `e__` prefixes where applicable. The S2 extracts and aggregate QC information are handled separately.

Run from the repository root, after preparing the local exports:

```r
root <- normalizePath(".", winslash = "/", mustWork = TRUE)
Sys.setenv(
  COPD_PROJECT_ROOT = root,
  COPD_INPUT_MODE = "sql",
  COPD_INPUT_DIR = file.path(root, "data_private", "input"),
  COPD_PREPARED_DIR = file.path(root, "data_private", "prepared"),
  COPD_RESULTS_DIR = file.path(root, "results_private")
)
Sys.unsetenv("COPD_REFERENCE_DIR")
source(file.path(root, "R", "R00_Import_and_Assemble_SQL_Exports.R"), encoding = "UTF-8")
# Review the fresh R00_PASS.txt and R00 manifests before proceeding.
source(file.path(root, "R", "R0_Data_Preparation_QC_Public.R"), encoding = "UTF-8")
```

Keep input, optional reference and prepared directories separate and nonnested. For exact historical alignment, set `COPD_REFERENCE_DIR` to the authorized complete reference directory instead of unsetting it. Review `R00_source_manifest.csv`, `R00_prepared_manifest.csv`, `R00_alignment_QC.csv` (when produced), and `R00_PASS.txt` in the prepared directory; then review R0's fresh QC report and `R0_PASS.txt`. A failed run must not be followed by analysis using stale prepared data or stale status files. See [R Analysis Guide](R_Analysis_Guide.md) for downstream analyses.

## 6. Study-snapshot reproduction targets

The following aggregate targets are from the study's locked extraction and R QC. They are **diagnostic checks, not instructions to modify data or enforce counts by excluding patients**. Exact patient-level agreement, variable definitions, missingness and ordering matter in addition to totals. R00/R0 and the later R modules implement further detailed checks.

### Cohort flow and outcomes

| Check | MIMIC-IV | eICU-CRD |
| --- | ---: | ---: |
| Adult COPD-related ICU stays | 13,491 | 13,833 |
| Selected index ICU stays | 9,111 | 9,868 |
| Complete early paired blood gas | 3,835 | 5,695 |
| No complete early paired blood gas | 5,276 | 4,173 |
| Qualifying hypercapnic acidosis | 1,128 | 2,504 |
| Mutually exclusive death by landmark | 52 | 46 |
| Mutually exclusive hospital departure | 2 | 36 |
| Mutually exclusive ICU departure | 65 | 310 |
| Total landmark exclusions | 119 | 392 |
| Common 24-h landmark cohort | 1,009 | 2,112 |
| Primary deaths | 201 | 249 |
| New paired blood gas in (12, 24] h | 615 | 943 |
| No new paired blood gas in (12, 24] h | 394 | 1,169 |

The mutually exclusive categories above are those used for final flow reporting, not raw overlapping exclusion counts. In eICU, death evidence from ICU and hospital records is deduplicated for reporting. All applicable cohort-flow balance checks must be zero.

### Primary and supporting variables

| Check | MIMIC-IV | eICU-CRD |
| --- | ---: | ---: |
| Observed GCS, 12 h / 24 h | 1,003 / 1,006 | 1,452 / 1,542 |
| Primary IMV positive, 12 h / 24 h | 503 / 382 | 520 / 453 |
| Equal-width HR observed | 1,006 | 2,084 |
| Equal-width SpO2 observed | 1,003 | 2,069 |
| CCI, median (IQR) | 6 (5-8) | 5 (3-6) |
| Any-position explicit AECOPD or ARF | 580 | 1,628 |
| First-listed / primary-priority explicit AECOPD or ARF | 117 | 920 |
| Legacy NIV evidence, 0-6 h | 36 | 195 |
| Revised documented NIV evidence, 0-6 h | 136 | 736 |
| Legacy vasopressor evidence, 0-6 h | 439 | 315 |
| Revised documented vasopressor evidence, 0-6 h | 439 | 252 |
| Lactate available by 12 h / 24 h | 914 / 939 | 991 / 1,029 |

Additional eICU timing/diagnosis checks: 490 patients without a usable primary-priority ICD subgroup flag; 22 with unknown hospital discharge status; entry-restricted GCS observed in 1,426 / 1,536 patients at 12 h / 24 h; entry-restricted IMV proxy positive in 143 / 131 patients. These audit counts must not replace the corresponding primary predictors.

### Severity-score checks (module 08)

All three total scores are available for all landmark patients in each cohort. The number with all component points present is not the number with complete raw clinical measurements.

| Score | MIMIC median (IQR) | MIMIC all points present | eICU median (IQR) | eICU all points present |
| --- | --- | ---: | --- | ---: |
| SAPS II | 41 (34-51) | 329 | 37 (28-46) | 446 |
| OASIS | 35 (29-41) | 951 | 30 (24-38) | 1,148 |
| SOFA | 6 (4-9) | 472 | 5 (3-7) | 944 |

In the historical eICU score audit, recalculated SAPS II and SOFA differ from the old local totals for 55 and 217 stays, respectively. These are audit results, not exclusions.

### Final revised treatment counts for S2 (module 11)

| Documented evidence, 0-6 h | MIMIC with / without paired BG | eICU with / without paired BG |
| --- | ---: | ---: |
| NIV | 312 / 377 | 1,648 / 584 |
| Vasopressor | 1,487 / 645 | 649 / 224 |

Use the full S2 group denominators in the cohort-flow table, not the final 24-hour landmark denominators. Do not sum repeated aggregate fields across landmark patients.

## 7. Direct source-relation inventory

The following lists are derived from the schema-qualified references in the released SQL, excluding comments. They describe direct inputs, not all transitive dependencies of upstream concepts. The module SQL remains the authoritative column-level requirement. Check the relation and column availability before running each module. In addition to the listed relations, eICU requires the local ID fields described in section 1.2.

### MIMIC-IV

Every module directly reads the following core relations: `mimiciv_derived.age`, `mimiciv_derived.bg`, `mimiciv_derived.icustay_detail`, `mimiciv_hosp.admissions`, `mimiciv_hosp.diagnoses_icd`. The additional relations for each module are listed below.

| Module | Additional direct relations |
| --- | --- |
| 01 | `mimiciv_derived.chemistry`, `mimiciv_derived.vitalsign` |
| 02 | `mimiciv_derived.vasoactive_agent`, `mimiciv_derived.ventilation` |
| 03 | `mimiciv_icu.chartevents` |
| 04 | None beyond the core relations |
| 05 | `mimiciv_derived.first_day_height`, `mimiciv_derived.first_day_weight` |
| 06 | `mimiciv_derived.chemistry`, `mimiciv_derived.complete_blood_count`, `mimiciv_derived.urine_output`, `mimiciv_derived.vasoactive_agent`, `mimiciv_derived.ventilation`, `mimiciv_derived.vitalsign`, `mimiciv_hosp.patients`, `mimiciv_icu.chartevents` |
| 07 | `mimiciv_derived.vitalsign` |
| 08 | `mimiciv_derived.first_day_sofa`, `mimiciv_derived.oasis`, `mimiciv_derived.sapsii` |
| 09 | `mimiciv_hosp.d_icd_diagnoses`, `mimiciv_icu.icustays` |
| 10 | `mimiciv_derived.ventilation`, `mimiciv_icu.chartevents` |
| 11 | `mimiciv_derived.oxygen_delivery`, `mimiciv_derived.vasoactive_agent`, `mimiciv_derived.ventilation`, `mimiciv_derived.ventilator_setting`, `mimiciv_hosp.labevents`, `mimiciv_icu.chartevents`, `mimiciv_icu.d_items`, `mimiciv_icu.inputevents` |

### eICU-CRD

Every module directly reads the following core relations: `eicu_crd.diagnosis`, `eicu_crd.lab`, `eicu_crd.patient`. The additional relations for each module are listed below.

| Module | Additional direct relations |
| --- | --- |
| 01 | `eicu_crd.vitalperiodic` |
| 02 | `eicu_crd.infusiondrug`, `eicu_crd.medication`, `eicu_crd.respiratorycare`, `eicu_crd.respiratorycharting` |
| 03 | `eicu_crd.nursecharting` |
| 04 | `eicu_crd.pasthistory` |
| 05 | None beyond the core relations |
| 06 | `eicu_crd.infusiondrug`, `eicu_crd.medication`, `eicu_crd.nursecharting`, `eicu_crd.respiratorycare`, `eicu_crd.respiratorycharting`, `eicu_crd.vitalperiodic` |
| 07 | `eicu_crd.vitalperiodic` |
| 08 | `eicu_crd.apacheapsvar`, `eicu_crd.infusiondrug`, `eicu_crd.vitalaperiodic`, `eicu_crd.vitalperiodic`, `eicu_crd_derived.pivoted_oasis`, `eicu_crd_derived.sapsii`, `eicu_crd_derived.sofa` |
| 09 | `eicu_crd.admissiondx` |
| 10 | `eicu_crd.apacheapsvar`, `eicu_crd.nursecharting`, `eicu_crd.respiratorycare`, `eicu_crd.respiratorycharting` |
| 11 | `eicu_crd.infusiondrug`, `eicu_crd.medication`, `eicu_crd.nursecharting`, `eicu_crd.respiratorycare`, `eicu_crd.respiratorycharting`, `eicu_crd.treatment` |

## 8. QC and troubleshooting before analysis

- If a module fails with a missing relation or column, resolve the database installation or verified local mapping first. Do not continue with a partially generated table.
- If cohort or key checks fail, inspect the database version, original COPD and index-stay selection, blood-gas mapping/specimen filter, measurement and discharge timing, and duplicate source records. Do not restrict a broader result by manually selecting patients to match the published count.
- If R00 rejects an export, check the exact basename, duplicate file versions, row limits, unique headers, missing-value formatting, timestamps and numeric precision. Modules 07-11 use the lettered filenames or their numbered alternatives, but never both. Exporting an intermediate table may produce a misleadingly plausible row count with the wrong columns.
- If R0 rejects overlapping variables or source flags, check the original definitions and alignment. Module 11's revised descriptive fields are not substitutions for the legacy or primary variables. Preserve the missing-value distinctions; never replace nulls with zero merely to pass a check.
- For modules 09 and 11, repeated aggregate fields must agree across all landmark rows. Investigate differences rather than averaging them. Record deviations from the reference outputs and the reason for any verified local adaptation.
- Record private file hashes, database/concept versions, and fresh QC results. The study team verified the released scripts against its local study data; this does not establish that an arbitrary independent installation will have equivalent derived inputs or reproduce historical ordering and values. In particular, the eICU local mappings and upstream derived-table generation remain prerequisites.

## 9. Data governance

The SQL outputs contain individual-level credentialed records, identifiers, clinical measurements, and/or source documentation. Keep all raw exports, intermediate tables, prepared workbooks, patient-level QC reports, RDS objects, predictions, and database connection information private. Do not commit them, historical result archives, or database dumps to a public repository. The repository provides extraction and analysis code and separately documented model parameters, not the study data. Any release of derived aggregate results or parameters must comply with the relevant data-use agreements. See [README.md](README.md) for the overall workflow and [Models/README.md](Models/README.md) for the model-parameter interpretation and limitations.
