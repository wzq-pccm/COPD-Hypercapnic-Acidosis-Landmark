-- ============================================================================
-- 04 | eICU-CRD: Age-adjusted Charlson Comorbidity Index (CCI)
-- Database: eICU-CRD v2.0 | PostgreSQL
-- Study: Comparative prognostic performance of later versus earlier clinical
-- information in ICU patients with COPD and documented hypercapnic acidosis.
--
-- Provenance: original EICU-04.txt. Only the legacy COPD diagnosis-dictionary
-- predicate is replaced by the direct ICD predicate used in module 01 and
-- the revision modules (EICU-A through E-v2). All other executable rules,
-- condition flags, weights, age points, output names and order are retained.
-- Standalone: execute the complete WITH ... SELECT statement as one task.
-- No other module must be run first.
--
-- Required relations (schema eicu_crd): diagnosis, patient, lab, pasthistory.
-- Historical lab import dependency: lab.labnameid (100090 = pH, 100086 =
-- PaCO2). Verify an equivalent mapping if this column or its codes differ
-- locally. Arterial origin of the pair is not independently verified.
-- No local diagnosis dictionary is queried.
--
-- Cohort: one adult index ICU stay per uniquepid (unitvisitnumber = 1,
-- lowest eligible patientunitstayid). Numeric age is retained; nonnumeric
-- or NULL age is assigned 90, following the historical extraction. Select
-- the closest complete same-offset pH/PaCO2 pair during ICU -12 to +6 h,
-- earlier offset on ties, then apply pH < 7.35 and PaCO2 > 45. Preserve the
-- original offset-based 24-h eligibility rule: unitdischargeoffset > 1440,
-- with hospitaldischargeoffset either NULL or > 1440.
--
-- CCI source: original study-specific reconstruction from structured
-- pasthistory paths in the selected ICU stay, not an ICD-based Charlson
-- mapping. Direct ICD matching above defines COPD cohort entry only.
-- Chronic pulmonary disease contributes one point by construction.
-- Other undocumented conditions contribute zero; this does not establish
-- their clinical absence. The original algorithm does not distinguish
-- complicated from uncomplicated diabetes. Severe liver disease supersedes
-- mild liver disease, and metastatic cancer supersedes nonmetastatic cancer.
-- Age points: <50 = 0; 50-59 = 1; 60-69 = 2; 70-79 = 3; >=80 = 4.
-- The original history extraction imposes no record-time/entry-time cutoff.
-- This is a retrospective descriptive characteristic for Table 1, not a
-- predictor in either primary model. Equivalence to a reference Charlson
-- implementation or to the MIMIC-IV ICD-based score has not been established.
--
-- Output: patientunitstayid, "CCI" (age-inclusive integer score).
-- Suggested local export: EICU-04.csv or EICU-04.xlsx (all rows).
-- Merge with module 01 by patientunitstayid; verify uniqueness, identical
-- stay sets, and no unmatched records. Retain the original uppercase CCI
-- column name required by R0. Do not replace age or other model predictors.
--
-- Study-snapshot QC references (not enforced filters):
--   2,112 unique landmark ICU stays; Table 1 median (IQR) CCI = 5 (3-6).
--   CCI should be nonmissing and at least 1 (COPD contributes one point).
--   Verify the stay set and per-stay CCI against the original merged data;
--   agreement of the median alone does not establish reproducibility.
--   These references do not establish a successful database rerun.
--
-- Data governance: output contains credentialed patient-level records.
-- Keep exports, identifiers and intermediate data local. Share only code.
-- ============================================================================

-- STEP 1. Identify COPD-related ICU stays using direct ICD codes.
-- COPD: ICD-9-CM 491.20 or ICD-10-CM J44.9.
-- AECOPD: ICD-9-CM 491.21 or ICD-10-CM J44.1.
-- Match at patientunitstayid level. No local diagnosis dictionary is queried.
WITH included_copd AS (
    SELECT DISTINCT
        dia.patientunitstayid

    FROM eicu_crd.diagnosis AS dia

    WHERE COALESCE(dia.icd9code, '')
      ~* E'(^|[^0-9A-Z])(491\\.20|J44\\.9|491\\.21|J44\\.1)([^0-9A-Z]|$)'
),

-- =========================================================
-- STEP 2. Select the index ICU stay before blood-gas eligibility
-- =========================================================
cohort AS (
    SELECT DISTINCT ON (pat.uniquepid)
        pat.uniquepid,
        pat.patienthealthsystemstayid,
        pat.patientunitstayid,

        -- Preserve the age interpretation already used in the L24 cohort.
        -- Numeric ages as given; '>89'/other nonnumeric values -> 90.
        CASE
            WHEN pat.age ~ '^[0-9]+$' THEN pat.age::integer
            ELSE 90
        END AS age_for_cci,

        pat.unitvisitnumber,
        pat.unitdischargeoffset,
        pat.hospitaldischargeoffset

    FROM eicu_crd.patient AS pat

    INNER JOIN included_copd AS copd
        ON copd.patientunitstayid = pat.patientunitstayid

    WHERE
        (
            CASE
                WHEN pat.age ~ '^[0-9]+$'
                    THEN pat.age::integer
                ELSE 90
            END
        ) BETWEEN 18 AND 120

      AND pat.unitvisitnumber = 1

    ORDER BY
        pat.uniquepid,
        pat.unitvisitnumber,
        pat.patientunitstayid
),

-- =========================================================
-- STEP 3. Pair pH and PaCO2 recorded at the same laboratory offset
-- =========================================================
abg_raw AS (
    SELECT
        lab.patientunitstayid,
        lab.labresultoffset,

        MAX(
            CASE
                WHEN lab.labnameid = 100090
                    THEN lab.labresult
            END
        ) AS ph,

        MAX(
            CASE
                WHEN lab.labnameid = 100086
                    THEN lab.labresult
            END
        ) AS paco2

    FROM eicu_crd.lab AS lab

    INNER JOIN cohort AS c
        ON c.patientunitstayid = lab.patientunitstayid

    WHERE lab.labnameid IN (
              100090,  -- pH
              100086   -- PaCO2
          )
      AND lab.labresult IS NOT NULL

    GROUP BY
        lab.patientunitstayid,
        lab.labresultoffset
),

-- =========================================================
-- Physiological-range cleaning
-- =========================================================
abg_clean AS (
    SELECT
        patientunitstayid,
        labresultoffset,

        CASE
            WHEN ph BETWEEN 6.8 AND 7.8
                THEN ph
            ELSE NULL
        END AS ph,

        CASE
            WHEN paco2 BETWEEN 10 AND 200
                THEN paco2
            ELSE NULL
        END AS paco2

    FROM abg_raw
),

-- =========================================================
-- STEP 4. Select the eligibility-defining paired blood gas
--
-- Window:
--   ICU -12 hours to ICU +6 hours
--
-- Select the closest complete paired ABG first.
-- =========================================================
baseline_abg AS (
    SELECT DISTINCT ON (c.patientunitstayid)
        c.uniquepid,
        c.patienthealthsystemstayid,
        c.patientunitstayid,
        c.age_for_cci,

        c.unitdischargeoffset,
        c.hospitaldischargeoffset,

        a.labresultoffset AS baseline_offset_min,
        a.ph AS baseline_ph,
        a.paco2 AS baseline_paco2

    FROM cohort AS c

    INNER JOIN abg_clean AS a
        ON a.patientunitstayid = c.patientunitstayid

    WHERE a.labresultoffset BETWEEN -720 AND 360
      AND a.ph IS NOT NULL
      AND a.paco2 IS NOT NULL

    ORDER BY
        c.patientunitstayid,
        ABS(a.labresultoffset) ASC,
        a.labresultoffset ASC
),

-- =========================================================
-- Apply hypercapnic-acidosis criteria after selecting
-- the closest paired ABG
-- =========================================================
baseline_acidosis AS (
    SELECT *
    FROM baseline_abg

    WHERE baseline_ph < 7.35
      AND baseline_paco2 > 45
),

-- =========================================================
-- STEP 5. Construct the common 24-hour landmark cohort
--
-- At 1440 minutes, patient must:
--   remain in ICU
--   have no documented hospital departure by the landmark
--   (NULL hospital discharge offset is allowed by the historical rule)
-- =========================================================
eligible_24h AS MATERIALIZED (
    SELECT
        b.uniquepid,
        b.patienthealthsystemstayid,
        b.patientunitstayid,
        b.age_for_cci,

        24::integer AS landmark_hour,
        1440::integer AS landmark_offset_min

    FROM baseline_acidosis AS b

    WHERE b.unitdischargeoffset IS NOT NULL
      AND b.unitdischargeoffset > 1440

      AND (
            b.hospitaldischargeoffset IS NULL
            OR b.hospitaldischargeoffset > 1440
          )
),

-- STEP 6. CCI source: structured past-history paths in the SELECTED
-- ICU stay. Disease identification / weights unchanged.
past_history_records AS MATERIALIZED (
    SELECT
        e.patientunitstayid,
        ph.pasthistorypath

    FROM eligible_24h AS e

    INNER JOIN eicu_crd.pasthistory AS ph
        ON ph.patientunitstayid = e.patientunitstayid

    WHERE ph.pasthistorypath LIKE
          'notes/Progress Notes/Past History/Organ Systems/%'
),

past_history_qc AS (
    SELECT
        patientunitstayid,
        COUNT(*)::integer AS past_history_record_count

    FROM past_history_records

    GROUP BY
        patientunitstayid
),

/* =========================================================================
   Charlson condition flags from the original past-history mapping
   ========================================================================= */
charlson_flags_from_history AS (
    SELECT
        patientunitstayid,

        MAX(
            CASE
                WHEN pasthistorypath LIKE
                     'notes/Progress Notes/Past History/Organ Systems/Cardiovascular (R)/Myocardial Infarction/%'
                    THEN 1
                ELSE 0
            END
        )::integer AS mi,

        MAX(
            CASE
                WHEN pasthistorypath LIKE
                     'notes/Progress Notes/Past History/Organ Systems/Cardiovascular (R)/Congestive Heart Failure/%'
                    THEN 1
                ELSE 0
            END
        )::integer AS chf,

        MAX(
            CASE
                WHEN pasthistorypath LIKE
                     'notes/Progress Notes/Past History/Organ Systems/Cardiovascular (R)/Peripheral Vascular Disease/%'
                    THEN 1
                ELSE 0
            END
        )::integer AS pvd,

        MAX(
            CASE
                WHEN pasthistorypath LIKE
                     'notes/Progress Notes/Past History/Organ Systems/Neurologic/Strokes/%'
                    THEN 1
                ELSE 0
            END
        )::integer AS cerebrovascular,

        MAX(
            CASE
                WHEN pasthistorypath LIKE
                     'notes/Progress Notes/Past History/Organ Systems/Neurologic/Dementia/%'
                    THEN 1
                ELSE 0
            END
        )::integer AS dementia,

        MAX(
            CASE
                WHEN pasthistorypath LIKE
                     'notes/Progress Notes/Past History/Organ Systems/Pulmonary/COPD/%'
                    THEN 1
                ELSE 0
            END
        )::integer AS chronic_pulm_history,

        MAX(
            CASE
                WHEN pasthistorypath LIKE
                     'notes/Progress Notes/Past History/Organ Systems/Rheumatic/Rheumatoid Arthritis/%'
                    THEN 1
                ELSE 0
            END
        )::integer AS rheum,

        MAX(
            CASE
                WHEN pasthistorypath LIKE
                     'notes/Progress Notes/Past History/Organ Systems/Gastrointestinal (R)/Peptic Ulcer Disease/%'
                    THEN 1
                ELSE 0
            END
        )::integer AS pud,

        MAX(
            CASE
                WHEN pasthistorypath LIKE
                     'notes/Progress Notes/Past History/Organ Systems/Gastrointestinal (R)/Liver Disease/%'
                    THEN 1
                ELSE 0
            END
        )::integer AS mild_liver,

        MAX(
            CASE
                WHEN pasthistorypath LIKE
                     'notes/Progress Notes/Past History/Organ Systems/Endocrine (R)/%Diabetes/%'
                    THEN 1
                ELSE 0
            END
        )::integer AS diabetes,

        MAX(
            CASE
                WHEN pasthistorypath LIKE
                     'notes/Progress Notes/Past History/Organ Systems/Neurologic/Paralysis/%'
                    THEN 1
                ELSE 0
            END
        )::integer AS paralysis,

        MAX(
            CASE
                WHEN pasthistorypath LIKE
                     'notes/Progress Notes/Past History/Organ Systems/Renal  (R)/Renal Failure/%'
                    THEN 1
                ELSE 0
            END
        )::integer AS renal,

        MAX(
            CASE
                WHEN pasthistorypath LIKE
                     'notes/Progress Notes/Past History/Organ Systems/Hematology/Oncology (R)/Cancer/%'
                 AND pasthistorypath NOT LIKE
                     'notes/Progress Notes/Past History/Organ Systems/Hematology/Oncology (R)/Cancer/Metastases/%'
                    THEN 1
                ELSE 0
            END
        )::integer AS malignancy,

        MAX(
            CASE
                WHEN pasthistorypath LIKE
                     'notes/Progress Notes/Past History/Organ Systems/Gastrointestinal (R)/Cirrhosis/%'
                    THEN 1
                ELSE 0
            END
        )::integer AS severe_liver,

        MAX(
            CASE
                WHEN pasthistorypath LIKE
                     'notes/Progress Notes/Past History/Organ Systems/Hematology/Oncology (R)/Cancer/Metastases/%'
                    THEN 1
                ELSE 0
            END
        )::integer AS metastatic,

        MAX(
            CASE
                WHEN pasthistorypath LIKE
                     'notes/Progress Notes/Past History/Organ Systems/Infectious Disease (R)/HIV (only)/%'
                    THEN 1
                ELSE 0
            END
        )::integer AS aids

    FROM past_history_records

    GROUP BY
        patientunitstayid
),

/* =========================================================================
   Complete Charlson condition flags.

   Chronic pulmonary disease is deliberately fixed to 1 because every patient
   entered the cohort through a COPD diagnosis. chronic_pulm_history_qc records
   whether COPD was ALSO explicitly documented in the structured past history.
   ========================================================================= */
charlson_flags AS (
    SELECT
        e.patientunitstayid,

        COALESCE(h.mi, 0)::integer AS mi,
        COALESCE(h.chf, 0)::integer AS chf,
        COALESCE(h.pvd, 0)::integer AS pvd,
        COALESCE(h.cerebrovascular, 0)::integer AS cerebrovascular,
        COALESCE(h.dementia, 0)::integer AS dementia,

        1::integer AS chronic_pulm,

        COALESCE(
            h.chronic_pulm_history,
            0
        )::integer AS chronic_pulm_history_qc,

        COALESCE(h.rheum, 0)::integer AS rheum,
        COALESCE(h.pud, 0)::integer AS pud,
        COALESCE(h.mild_liver, 0)::integer AS mild_liver,
        COALESCE(h.diabetes, 0)::integer AS diabetes,
        COALESCE(h.paralysis, 0)::integer AS paralysis,
        COALESCE(h.renal, 0)::integer AS renal,
        COALESCE(h.malignancy, 0)::integer AS malignancy,
        COALESCE(h.severe_liver, 0)::integer AS severe_liver,
        COALESCE(h.metastatic, 0)::integer AS metastatic,
        COALESCE(h.aids, 0)::integer AS aids

    FROM eligible_24h AS e

    LEFT JOIN charlson_flags_from_history AS h
        ON h.patientunitstayid = e.patientunitstayid
),

/* =========================================================================
   STEP 7. Disease-weighted Charlson score

   Supersession rules:
     severe liver disease -> do not additionally count mild liver disease
     metastatic cancer    -> do not additionally count non-metastatic malignancy
   ========================================================================= */
cci_scores AS (
    SELECT
        patientunitstayid,

        (
              mi
            + chf
            + pvd
            + cerebrovascular
            + dementia
            + chronic_pulm
            + rheum
            + pud
            + CASE
                  WHEN severe_liver = 1 THEN 0
                  ELSE mild_liver
              END
            + diabetes
            + 2 * paralysis
            + 2 * renal
            + CASE
                  WHEN metastatic = 1 THEN 0
                  ELSE 2 * malignancy
              END
            + 3 * severe_liver
            + 6 * metastatic
            + 6 * aids
        )::integer AS cci_disease_only,

        mi,
        chf,
        pvd,
        cerebrovascular,
        dementia,
        chronic_pulm,
        chronic_pulm_history_qc,
        rheum,
        pud,
        mild_liver,
        severe_liver,
        diabetes,
        paralysis,
        renal,
        malignancy,
        metastatic,
        aids

    FROM charlson_flags
)

-- STEP 8. Output only the ICU stay ID and the age-adjusted CCI.
SELECT
    e.patientunitstayid,
    (
        cs.cci_disease_only
        + CASE
            WHEN e.age_for_cci < 50 THEN 0
            WHEN e.age_for_cci BETWEEN 50 AND 59 THEN 1
            WHEN e.age_for_cci BETWEEN 60 AND 69 THEN 2
            WHEN e.age_for_cci BETWEEN 70 AND 79 THEN 3
            ELSE 4
          END
    )::integer AS "CCI"
FROM eligible_24h AS e
INNER JOIN cci_scores AS cs
    ON cs.patientunitstayid = e.patientunitstayid
ORDER BY e.patientunitstayid;
