-- ============================================================================
-- 04 | MIMIC-IV: Age-adjusted Charlson Comorbidity Index (CCI)
-- Database: MIMIC-IV v3.1 | PostgreSQL
-- Study: Comparative prognostic performance of later versus earlier clinical
-- information in ICU patients with COPD and documented hypercapnic acidosis.
--
-- Provenance: original MIMIC-04.txt, with arterial-only cohort selection.
-- The original cohort, ICD mappings, age points, disease weights, score
-- hierarchy and output schema are retained for reproduction of the study.
-- Cleanup statements are scoped to the session's temporary schema.
-- This script independently reconstructs the common 24-hour landmark cohort.
-- Execute the entire file in ONE database session.
--
-- Required source relations:
--   mimiciv_hosp.diagnoses_icd, mimiciv_hosp.admissions,
--   mimiciv_derived.icustay_detail, mimiciv_derived.age, mimiciv_derived.bg.
-- Record the versions of the locally generated derived concepts when rerunning;
-- their historical generation version is not recorded in the supplied script.
--
-- IMPORTANT: This is the original study-specific ICD-based CCI reconstruction,
-- not a verified reproduction of the official MIMIC Charlson implementation.
-- The original script calls for comparison with official scores on overlapping
-- admissions before publication. That validation has not been established by
-- this code cleanup. The historical mapping, including broad ICD prefixes and
-- the original metastatic-cancer Boolean expression, is retained unchanged.
-- Do not silently substitute a different mapping or the official derived score:
-- doing so may change the published descriptive estimates.
--
-- The score uses diagnoses recorded for the selected hospital admission and
-- may include diagnoses coded after the landmark. It is a retrospective
-- descriptive characteristic, NOT a predictor in either primary model.
-- Absence of a recorded diagnostic category is scored zero and does not prove
-- absence of disease. Chronic pulmonary disease contributes one point by
-- construction because COPD is an eligibility condition.
-- Age points: <50 = 0; 50-59 = 1; 60-69 = 2; 70-79 = 3; >=80 = 4.
-- Severe liver disease, complicated diabetes and metastatic cancer take
-- precedence over their corresponding lower-weight disease categories.
--
-- Output: subject_id, hadm_id, stay_id, "CCI" (age-inclusive integer score).
-- Suggested local export: MIMIC-04.csv or MIMIC-04.xlsx (all rows).
-- Merge with module 01 by stay_id; verify one row per stay, identical stay
-- sets, and agreement of subject_id and hadm_id. Preserve the uppercase
-- output name CCI required by the original R0 data-preparation input.
--
-- Study-snapshot reference checks (not enforced filters):
--   1009 unique stays and patients in the final landmark cohort.
--   Table 1: MIMIC-IV CCI median (IQR) = 6 (5-8).
--   Check missing scores, duplicates, and the full distribution on the local
--   export. The manuscript reference is not a substitute for row-level QC.
--   Cross-database equivalence of the original CCI definitions is not established.
--
-- Data governance: output contains credentialed patient-level records.
-- Keep exports, identifiers, and intermediate data local. Share only code.
-- ============================================================================

-- Optional session settings
-- SET statement_timeout = 0;
-- SET jit = off;
-- SET work_mem = '256MB';


-- =========================================================
-- STEP 0. Remove temporary tables from a previous run
-- =========================================================

DROP TABLE IF EXISTS pg_temp.tmp_cci24_final;
DROP TABLE IF EXISTS pg_temp.tmp_cci24_complete;
DROP TABLE IF EXISTS pg_temp.tmp_cci24_events;
DROP TABLE IF EXISTS pg_temp.tmp_cci24_cohort;
DROP TABLE IF EXISTS pg_temp.tmp_cci24_baseline;
DROP TABLE IF EXISTS pg_temp.tmp_cci24_bg;
DROP TABLE IF EXISTS pg_temp.tmp_cci24_basic;
DROP TABLE IF EXISTS pg_temp.tmp_cci24_copd_hadm;


-- =========================================================
-- STEP 1. COPD-related hospital admissions
-- =========================================================

CREATE TEMP TABLE tmp_cci24_copd_hadm
ON COMMIT PRESERVE ROWS AS
SELECT DISTINCT
    hadm_id
FROM mimiciv_hosp.diagnoses_icd
WHERE
    (
        icd_version = 9
        AND icd_code IN (
                '49120',
                '49121',
                '49122',
                '4918',
                '4919',
                '4928',
                '496'
            )
    )
    OR
    (
        icd_version = 10
        AND icd_code IN (
                'J440',
                'J441',
                'J448',
                'J449',
                'J430',
                'J431',
                'J432',
                'J438',
                'J439'
            )
    );

CREATE INDEX tmp_cci24_copd_hadm_idx
    ON tmp_cci24_copd_hadm (hadm_id);

ANALYZE tmp_cci24_copd_hadm;


-- =========================================================
-- STEP 2. First ICU stay from the earliest eligible
-- COPD-related hospitalization for each patient
-- =========================================================

CREATE TEMP TABLE tmp_cci24_basic
ON COMMIT PRESERVE ROWS AS
SELECT DISTINCT ON (icu.subject_id)
    icu.subject_id,
    icu.stay_id,
    icu.hadm_id,
    icu.icu_intime,
    icu.icu_outtime,
    icu.admittime
FROM mimiciv_derived.icustay_detail AS icu
INNER JOIN mimiciv_derived.age AS age
    ON age.hadm_id = icu.hadm_id
INNER JOIN tmp_cci24_copd_hadm AS copd
    ON copd.hadm_id = icu.hadm_id
WHERE icu.first_icu_stay = TRUE
  AND age.age BETWEEN 18 AND 120
ORDER BY
    icu.subject_id,
    icu.icu_intime ASC,
    icu.stay_id ASC;

CREATE UNIQUE INDEX tmp_cci24_basic_stay_idx
    ON tmp_cci24_basic (stay_id);

CREATE INDEX tmp_cci24_basic_hadm_idx
    ON tmp_cci24_basic (hadm_id);

CREATE INDEX tmp_cci24_basic_subject_hadm_idx
    ON tmp_cci24_basic (subject_id, hadm_id);

ANALYZE tmp_cci24_basic;


-- =========================================================
-- STEP 3. Extract complete paired blood gases in the
-- baseline window: ICU -12 hours to ICU +6 hours
--
-- Only explicitly documented arterial specimens (specimen = 'ART.')
-- are eligible, matching the first and second L24 scripts.
-- Select the closest complete arterial record first, then apply
-- pH < 7.35 and PaCO2 > 45 mmHg in STEP 4.
-- =========================================================

CREATE TEMP TABLE tmp_cci24_bg
ON COMMIT PRESERVE ROWS AS
SELECT
    b.subject_id,
    b.stay_id,
    b.hadm_id,
    b.icu_intime,
    b.icu_outtime,
    b.admittime,
    bg.charttime,
    bg.ph,
    bg.pco2
FROM tmp_cci24_basic AS b
INNER JOIN mimiciv_derived.bg AS bg
    ON bg.subject_id = b.subject_id
   AND bg.hadm_id = b.hadm_id
   AND bg.charttime BETWEEN
       b.icu_intime - INTERVAL '12 hour'
       AND b.icu_intime + INTERVAL '6 hour'
WHERE bg.ph IS NOT NULL
  AND bg.pco2 IS NOT NULL
  AND bg.specimen = 'ART.';  -- strict arterial specimens only

CREATE INDEX tmp_cci24_bg_stay_time_idx
    ON tmp_cci24_bg (stay_id, charttime);

ANALYZE tmp_cci24_bg;


-- =========================================================
-- STEP 4. Select the paired blood gas closest to ICU admission
--
-- Important:
-- Select the closest complete arterial paired blood gas first, then apply:
--   pH < 7.35
--   PaCO2 > 45 mmHg
-- =========================================================

CREATE TEMP TABLE tmp_cci24_baseline
ON COMMIT PRESERVE ROWS AS
SELECT DISTINCT ON (stay_id)
    subject_id,
    stay_id,
    hadm_id,
    icu_intime,
    icu_outtime,
    admittime,
    charttime AS baseline_bg_time,
    ph AS baseline_ph,
    pco2 AS baseline_pco2
FROM tmp_cci24_bg
ORDER BY
    stay_id,
    ABS(EXTRACT(EPOCH FROM (charttime - icu_intime))) ASC,
    charttime ASC;

DELETE FROM tmp_cci24_baseline
WHERE baseline_ph >= 7.35
   OR baseline_pco2 <= 45;

CREATE UNIQUE INDEX tmp_cci24_baseline_stay_idx
    ON tmp_cci24_baseline (stay_id);

CREATE INDEX tmp_cci24_baseline_hadm_idx
    ON tmp_cci24_baseline (hadm_id);

ANALYZE tmp_cci24_baseline;


-- =========================================================
-- STEP 5. Construct the common eligible 24-hour cohort
--
-- At ICU admission +24 hours, the patient must:
--   remain alive
--   remain hospitalized
--   remain in the ICU
-- =========================================================

CREATE TEMP TABLE tmp_cci24_cohort
ON COMMIT PRESERVE ROWS AS
SELECT
    b.subject_id,
    b.stay_id,
    b.hadm_id,
    b.icu_intime,
    24::integer AS landmark_hour,
    b.icu_intime + INTERVAL '12 hour' AS landmark_time_12h,
    b.icu_intime + INTERVAL '24 hour' AS landmark_time_24h
FROM tmp_cci24_baseline AS b
INNER JOIN mimiciv_hosp.admissions AS a
    ON a.hadm_id = b.hadm_id
WHERE
    (
        a.deathtime IS NULL
        OR a.deathtime > b.icu_intime + INTERVAL '24 hour'
    )
    AND
    (
        a.dischtime IS NULL
        OR a.dischtime > b.icu_intime + INTERVAL '24 hour'
    )
    AND
    (
        b.icu_outtime IS NULL
        OR b.icu_outtime > b.icu_intime + INTERVAL '24 hour'
    );

CREATE UNIQUE INDEX tmp_cci24_cohort_stay_idx
    ON tmp_cci24_cohort (stay_id);

ANALYZE tmp_cci24_cohort;



-- =========================================================
-- STEP 6. Reconstruct the original age-adjusted CCI
-- Normalize diagnosis codes; preserve the historical category mappings,
-- disease severity hierarchies, and weights used for the study.
-- =========================================================
-- Diagnosis coding normalized (MIMIC ICD codes have no decimal points).
WITH diagnosis_codes AS (
 SELECT c.hadm_id, d.icd_version,
        UPPER(REPLACE(TRIM(d.icd_code), '.', '')) AS code
 FROM tmp_cci24_cohort c
 LEFT JOIN mimiciv_hosp.diagnoses_icd d ON d.hadm_id=c.hadm_id
),
flags AS (
 SELECT hadm_id,
 MAX((
   (icd_version=9 AND (code LIKE '410%' OR code LIKE '412%')) OR
   (icd_version=10 AND (code LIKE 'I21%' OR code LIKE 'I22%' OR code='I252'))
 )::int) AS mi,
 MAX((
   (icd_version=9 AND (code LIKE '428%' OR code IN ('39891','40201','40211','40291','40401','40403','40411','40413','40491','40493'))) OR
   (icd_version=10 AND (code LIKE 'I50%' OR code IN ('I099','I110','I130','I132','I255','I420','I425','I426','I427','I428','I429','P290')))
 )::int) AS chf,
 MAX((
   (icd_version=9 AND (code LIKE '440%' OR code LIKE '441%' OR code LIKE '443%' OR code LIKE '444%' OR code IN ('0930','4373','4471','5571','5579','V434'))) OR
   (icd_version=10 AND (code LIKE 'I70%' OR code LIKE 'I71%' OR code LIKE 'I72%' OR code LIKE 'I73%' OR code LIKE 'I74%' OR code LIKE 'I77%' OR code LIKE 'K55%' OR code='Z958'))
 )::int) AS pvd,
 MAX((
   (icd_version=9 AND (code LIKE '430%' OR code LIKE '431%' OR code LIKE '432%' OR code LIKE '433%' OR code LIKE '434%' OR code LIKE '435%' OR code LIKE '436%' OR code LIKE '437%' OR code LIKE '438%')) OR
   (icd_version=10 AND (code LIKE 'G45%' OR code LIKE 'G46%' OR code LIKE 'I60%' OR code LIKE 'I61%' OR code LIKE 'I62%' OR code LIKE 'I63%' OR code LIKE 'I64%' OR code LIKE 'I65%' OR code LIKE 'I66%' OR code LIKE 'I67%' OR code LIKE 'I68%' OR code LIKE 'I69%'))
 )::int) AS cerebrovascular,
 MAX((
   (icd_version=9 AND (code LIKE '290%' OR code LIKE '2941%' OR code LIKE '3310%' OR code LIKE '3311%' OR code LIKE '3312%')) OR
   (icd_version=10 AND (code LIKE 'F00%' OR code LIKE 'F01%' OR code LIKE 'F02%' OR code LIKE 'F03%' OR code LIKE 'G30%' OR code LIKE 'G31%'))
 )::int) AS dementia,
 MAX((
   (icd_version=9 AND (code LIKE '490%' OR code LIKE '491%' OR code LIKE '492%' OR code LIKE '493%' OR code LIKE '494%' OR code LIKE '495%' OR code LIKE '496%' OR code LIKE '500%' OR code LIKE '501%' OR code LIKE '502%' OR code LIKE '503%' OR code LIKE '504%' OR code LIKE '505%' OR code LIKE '506%' OR code LIKE '507%' OR code LIKE '508%' OR code LIKE '515%' OR code LIKE '516%' OR code LIKE '517%')) OR
   (icd_version=10 AND (code LIKE 'J4%' OR code LIKE 'J6%' OR code LIKE 'J7%' OR code LIKE 'J8%' OR code LIKE 'J9%' OR code LIKE 'I27%'))
 )::int) AS pulmonary,
 MAX((
   (icd_version=9 AND (code LIKE '710%' OR code LIKE '714%' OR code LIKE '725%')) OR
   (icd_version=10 AND (code LIKE 'M05%' OR code LIKE 'M06%' OR code LIKE 'M08%' OR code LIKE 'M12%' OR code LIKE 'M30%' OR code LIKE 'M31%' OR code LIKE 'M32%' OR code LIKE 'M33%' OR code LIKE 'M34%' OR code LIKE 'M35%' OR code LIKE 'M36%'))
 )::int) AS rheumatic,
 MAX((
   (icd_version=9 AND (code LIKE '531%' OR code LIKE '532%' OR code LIKE '533%' OR code LIKE '534%')) OR
   (icd_version=10 AND (code LIKE 'K25%' OR code LIKE 'K26%' OR code LIKE 'K27%' OR code LIKE 'K28%'))
 )::int) AS pud,
 MAX((
   (icd_version=9 AND (code LIKE '571%' OR code LIKE '570%' OR code LIKE '573%')) OR
   (icd_version=10 AND (code LIKE 'B18%' OR code LIKE 'K70%' OR code LIKE 'K71%' OR code LIKE 'K73%' OR code LIKE 'K74%' OR code LIKE 'K76%'))
 )::int) AS liver_any,
 MAX((
   (icd_version=9 AND (code LIKE '4560%' OR code LIKE '4561%' OR code LIKE '4562%' OR code LIKE '5722%' OR code LIKE '5723%' OR code LIKE '5724%' OR code LIKE '5728%')) OR
   (icd_version=10 AND (code LIKE 'I85%' OR code LIKE 'I864%' OR code LIKE 'K704%' OR code LIKE 'K711%' OR code LIKE 'K721%' OR code LIKE 'K729%' OR code LIKE 'K765%' OR code LIKE 'K766%' OR code LIKE 'K767%'))
 )::int) AS liver_severe,
 MAX((
   (icd_version=9 AND code LIKE '250%') OR
   (icd_version=10 AND (code LIKE 'E10%' OR code LIKE 'E11%' OR code LIKE 'E12%' OR code LIKE 'E13%' OR code LIKE 'E14%'))
 )::int) AS dm_any,
 MAX((
   (icd_version=9 AND (code LIKE '2504%' OR code LIKE '2505%' OR code LIKE '2506%' OR code LIKE '2507%')) OR
   (icd_version=10 AND (code LIKE 'E102%' OR code LIKE 'E103%' OR code LIKE 'E104%' OR code LIKE 'E105%' OR code LIKE 'E107%' OR code LIKE 'E112%' OR code LIKE 'E113%' OR code LIKE 'E114%' OR code LIKE 'E115%' OR code LIKE 'E117%' OR code LIKE 'E132%' OR code LIKE 'E133%' OR code LIKE 'E134%' OR code LIKE 'E135%' OR code LIKE 'E137%' OR code LIKE 'E142%' OR code LIKE 'E143%' OR code LIKE 'E144%' OR code LIKE 'E145%' OR code LIKE 'E147%'))
 )::int) AS dm_complicated,
 MAX((
   (icd_version=9 AND (code LIKE '342%' OR code LIKE '343%' OR code LIKE '344%')) OR
   (icd_version=10 AND (code LIKE 'G81%' OR code LIKE 'G82%' OR code LIKE 'G83%'))
 )::int) AS paralysis,
 MAX((
   (icd_version=9 AND (code LIKE '585%' OR code LIKE '586%' OR code LIKE '582%' OR code LIKE '583%' OR code LIKE '588%' OR code LIKE 'V42%' OR code LIKE 'V45%' OR code LIKE 'V56%')) OR
   (icd_version=10 AND (code LIKE 'N03%' OR code LIKE 'N05%' OR code LIKE 'N18%' OR code LIKE 'N19%' OR code LIKE 'Z49%' OR code LIKE 'Z94%' OR code LIKE 'Z99%'))
 )::int) AS renal,
 MAX((
   (icd_version=9 AND (code LIKE '140%' OR code LIKE '141%' OR code LIKE '142%' OR code LIKE '143%' OR code LIKE '144%' OR code LIKE '145%' OR code LIKE '146%' OR code LIKE '147%' OR code LIKE '148%' OR code LIKE '149%' OR code LIKE '15%' OR code LIKE '16%' OR code LIKE '17%' OR code LIKE '18%' OR code LIKE '19%' OR code LIKE '20%' OR code LIKE '202%' OR code LIKE '203%' OR code LIKE '204%' OR code LIKE '205%' OR code LIKE '206%' OR code LIKE '207%' OR code LIKE '208%')) OR
   (icd_version=10 AND (code LIKE 'C0%' OR code LIKE 'C1%' OR code LIKE 'C2%' OR code LIKE 'C3%' OR code LIKE 'C4%' OR code LIKE 'C5%' OR code LIKE 'C6%' OR code LIKE 'C7%' OR code LIKE 'C8%' OR code LIKE 'C9%'))
 )::int) AS cancer_any,
 MAX((
   (icd_version=9 AND code LIKE '196%' OR code LIKE '197%' OR code LIKE '198%' OR code LIKE '199%') OR
   (icd_version=10 AND (code LIKE 'C77%' OR code LIKE 'C78%' OR code LIKE 'C79%' OR code LIKE 'C80%'))
 )::int) AS metastatic,
 MAX((
   (icd_version=9 AND (code LIKE '042%' OR code LIKE '043%' OR code LIKE '044%')) OR
   (icd_version=10 AND (code LIKE 'B20%' OR code LIKE 'B21%' OR code LIKE 'B22%' OR code LIKE 'B24%'))
 )::int) AS aids
 FROM diagnosis_codes
 GROUP BY hadm_id
),
score AS (
 SELECT c.hadm_id,
   (CASE WHEN a.age < 50 THEN 0 WHEN a.age < 60 THEN 1 WHEN a.age < 70 THEN 2 WHEN a.age < 80 THEN 3 ELSE 4 END) AS age_score,
   (COALESCE(f.mi,0) + COALESCE(f.chf,0) + COALESCE(f.pvd,0) + COALESCE(f.cerebrovascular,0)
    + COALESCE(f.dementia,0) + 1 /* COPD */ + COALESCE(f.rheumatic,0) + COALESCE(f.pud,0)
    + CASE WHEN COALESCE(f.liver_severe,0)=1 THEN 3 WHEN COALESCE(f.liver_any,0)=1 THEN 1 ELSE 0 END
    + CASE WHEN COALESCE(f.dm_complicated,0)=1 THEN 2 WHEN COALESCE(f.dm_any,0)=1 THEN 1 ELSE 0 END
    + 2*COALESCE(f.paralysis,0) + 2*COALESCE(f.renal,0)
    + CASE WHEN COALESCE(f.metastatic,0)=1 THEN 6 WHEN COALESCE(f.cancer_any,0)=1 THEN 2 ELSE 0 END
    + 6*COALESCE(f.aids,0)) AS disease_cci
 FROM tmp_cci24_cohort c
 JOIN mimiciv_derived.age a ON a.hadm_id=c.hadm_id
 LEFT JOIN flags f ON f.hadm_id=c.hadm_id
)
-- Final output: one row per selected stay, subject to the original joins.
SELECT c.subject_id, c.hadm_id, c.stay_id,
       (s.disease_cci + s.age_score)::integer AS "CCI"
FROM tmp_cci24_cohort AS c
JOIN score AS s ON s.hadm_id = c.hadm_id
ORDER BY c.subject_id, c.hadm_id, c.stay_id;
-- Optional QC (run separately in the same database session).
-- The CCI query above remains the only active result set.
-- SELECT COUNT(*) AS n_rows,
--        COUNT(DISTINCT stay_id) AS n_stays,
--        COUNT(DISTINCT subject_id) AS n_patients
-- FROM tmp_cci24_cohort;
--
-- Check the exported final result for 1009 unique stays, nonmissing CCI,
-- and a median (IQR) of 6 (5-8), using the same summary convention as R1.
-- Compare individual scores with the historical extract and with official
-- Charlson scores if available; document discrepancies without overwriting
-- the historical study-specific CCI.
