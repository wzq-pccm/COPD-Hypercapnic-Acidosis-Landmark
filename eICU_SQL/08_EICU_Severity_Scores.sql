-- ============================================================================
-- 08_EICU_Severity_Scores.sql
-- Public-release SQL for eICU-CRD v2.0 / PostgreSQL
--
-- Study:
-- Comparative prognostic performance of later versus earlier clinical
-- information in ICU patients with COPD and documented hypercapnic acidosis:
-- a paired landmark analysis with external validation
--
-- PURPOSE
--   Extract and reconstruct first-day ICU severity scores for the common
--   24-hour landmark cohort used in the external validation analyses.
--
-- FORMAL BENCHMARK FIELDS USED BY THE R ANALYSIS
--   sapsii_recalculated      : SAPS II total reconstructed from available
--                              first-day input variables using standard points.
--   oasis_local_total        : OASIS total from the local pivoted_oasis table.
--   full_sofa_recalculated   : six-component SOFA total reconstructed from
--                              available first-day input variables using
--                              standard points.
--
-- IMPORTANT INTERPRETATION
--   1. COPD cohort entry uses direct diagnosis-code matching at the
--      patientunitstayid level:
--        ICD-9-CM 491.20 or 491.21
--        ICD-10-CM J44.9 or J44.1
--      No local diagnosis dictionary is queried.
--   2. The score inputs are based on database-specific first-day derived
--      implementations. Exact timestamps of all upstream input measurements
--      cannot be independently verified from the derived score tables.
--      These scores are therefore retrospective first-day reference measures,
--      not scores proven to have been available in real time at 12 or 24 h.
--   3. SAPS II and SOFA component points remain NULL when the required input
--      is unavailable. Missing component points contribute zero only when the
--      final total is summed, matching the scoring implementation used in the
--      study. No additional statistical imputation is performed for these
--      conventional severity scores.
--   4. OASIS is not redefined. Its existing total is retained and checked
--      against the exported component-point sum.
--   5. Stored local SAPS II and SOFA totals are retained only as QC
--      comparators. They are not the formal eICU benchmark totals used in R.
--   6. hospital_death_flag and score-specific source probabilities are QC
--      fields only. The study outcome is the separately derived 28-day
--      post-landmark in-hospital mortality outcome (249 events in 2,112
--      patients) merged in the R analysis.
--   7. The raw 0-24 h vital, laboratory, APACHE, and vasoactive-infusion
--      extracts are source audits. They do not establish the exact temporal
--      provenance of the locally derived first-day score inputs.
--
-- EXPECTED COHORT AND SCORE QC TARGETS
--   Common 24-h landmark cohort: 2,112 unique ICU stays.
--   Expected score distributions from the locked R analysis:
--     SAPS II: median 37 (IQR 28-46); all 15 component points present: 446.
--     OASIS:   median 30 (IQR 24-38); all 10 component points present: 1,148.
--     SOFA:    median 5  (IQR 3-7);  all 6 component points present: 944.
--   All three total scores are expected to be available for all 2,112 stays.
--   Recalculated-vs-local score differences are diagnostic QC results, not
--   cohort exclusions: SAPS II differs for 55 stays and SOFA for 217 stays in
--   the locked analysis.
--
-- OUTPUT
--   Exactly one patient-level result set ordered by the three eICU identifiers.
--   Expected rows: 2,112.
--   Expected columns: 168, matching R0_Data_Preparation_QC.R (EICU_B).
--   Suggested export filename: EICU-B.xlsx or EICU-B.csv.
--   Patient-level exports must not be committed to the public repository.
--
-- REQUIRED TABLES
--   eicu_crd.patient
--   eicu_crd.diagnosis
--   eicu_crd.lab
--   eicu_crd.vitalperiodic
--   eicu_crd.vitalaperiodic
--   eicu_crd.apacheapsvar
--   eicu_crd.infusiondrug
--   eicu_crd_derived.sapsii
--   eicu_crd_derived.sofa
--   eicu_crd_derived.pivoted_oasis
--
-- REFERENCES FOR SCORING IMPLEMENTATION
--   https://github.com/MIT-LCP/mimic-code/blob/main/mimic-iv/concepts/score/sapsii.sql
--   https://github.com/MIT-LCP/mimic-code/blob/main/mimic-iv/concepts/score/sofa.sql
--   https://github.com/MIT-LCP/eicu-code/blob/main/concepts/pivoted/pivoted-oasis.sql
--
-- REPRODUCIBILITY NOTE
--   This public-release file preserves the executable SQL from the final
--   revision-stage EICU-B-v2 script. It has been statically audited against the
--   R0/R3 interfaces and final supplementary results, but it has not been
--   re-executed against the local eICU database in this environment.
--
-- Run all statements in one PostgreSQL session. No permanent tables are
-- created. Temporary tables use ON COMMIT PRESERVE ROWS.
-- ============================================================================

DROP TABLE IF EXISTS pg_temp.tmp_eicu_bv2_final;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_bv2_source_sofa;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_bv2_components;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_bv2_inputs;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_bv2_raw_labs;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_bv2_raw_vitals;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_bv2_raw_vital_events;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_bv2_apache;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_stage3b_vaso_summary;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_stage3b_vaso_normalized;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_stage3b_vaso_raw;

-- STEP 0. Remove only this task's temporary tables if they exist
-- =========================================================

DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_cohort;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_eligibility_bg;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_abg_events;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_basic;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_copd_stays;

-- =========================================================
-- STEP 1. Identify COPD-related ICU stays using direct ICD codes
--
-- Cross-check definition transplanted from the prior public-release eICU code:
--   COPD:   ICD-9-CM 491.20 or ICD-10-CM J44.9
--   AECOPD: ICD-9-CM 491.21 or ICD-10-CM J44.1
--
-- IMPORTANT:
--   * Only the diagnosis-code predicate is changed in this cross-check.
--   * Matching remains at patientunitstayid level, exactly as in the current
--     study's original EICU-A logic, so later index-stay/ABG/landmark rules
--     are not altered.
--   * No local dictionary schema is queried.
-- =========================================================

CREATE TEMP TABLE tmp_eicu_l24_copd_stays
ON COMMIT PRESERVE ROWS AS

SELECT DISTINCT
    dia.patientunitstayid

FROM eicu_crd.diagnosis AS dia

WHERE COALESCE(dia.icd9code, '')
      ~* E'(^|[^0-9A-Z])(491\\.20|J44\\.9|491\\.21|J44\\.1)([^0-9A-Z]|$)';

CREATE UNIQUE INDEX tmp_eicu_l24_copd_stays_idx
    ON tmp_eicu_l24_copd_stays (patientunitstayid);

ANALYZE tmp_eicu_l24_copd_stays;


-- =========================================================
-- STEP 2. Select the first ICU stay for each unique patient
-- before applying ABG eligibility
--
-- This preserves the established eICU cohort convention:
--   age 18-120;
--   unitvisitnumber = 1;
--   one ICU stay per uniquepid.
-- =========================================================

CREATE TEMP TABLE tmp_eicu_l24_basic
ON COMMIT PRESERVE ROWS AS

SELECT DISTINCT ON (pat.uniquepid)

    pat.uniquepid,
    pat.patienthealthsystemstayid,
    pat.patientunitstayid,

    CASE
        WHEN pat.age ~ '^[0-9]+$'
            THEN pat.age::integer
        ELSE 90
    END AS age,

    pat.gender,

    CASE
        WHEN LOWER(TRIM(COALESCE(pat.gender, ''))) = 'female'
            THEN 1
        WHEN LOWER(TRIM(COALESCE(pat.gender, ''))) = 'male'
            THEN 0
        ELSE NULL
    END AS female,

    pat.unitvisitnumber,
    pat.unitdischargeoffset,
    pat.hospitaldischargeoffset,
    pat.unitdischargestatus,
    pat.hospitaldischargestatus

FROM eicu_crd.patient AS pat

INNER JOIN tmp_eicu_l24_copd_stays AS copd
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
    pat.patientunitstayid;

CREATE UNIQUE INDEX tmp_eicu_l24_basic_unitstay_idx
    ON tmp_eicu_l24_basic (patientunitstayid);

CREATE INDEX tmp_eicu_l24_basic_healthstay_idx
    ON tmp_eicu_l24_basic (patienthealthsystemstayid);

CREATE INDEX tmp_eicu_l24_basic_uniquepid_idx
    ON tmp_eicu_l24_basic (uniquepid);

ANALYZE tmp_eicu_l24_basic;


-- =========================================================
-- STEP 3. Extract complete paired ABGs needed for eligibility
-- and both information cutoffs
--
-- Broad extraction window:
--   ICU -12 h through ICU +24 h
--   offset -720 through +1440 minutes.
--
-- pH labnameid:    100090
-- PaCO2 labnameid: 100086
-- =========================================================

CREATE TEMP TABLE tmp_eicu_l24_abg_events
ON COMMIT PRESERVE ROWS AS

WITH abg_raw AS (

    SELECT
        b.uniquepid,
        b.patienthealthsystemstayid,
        b.patientunitstayid,

        lab.labresultoffset::integer AS offset_min,

        MAX(
            CASE
                WHEN lab.labnameid = 100090
                    THEN lab.labresult
            END
        ) AS ph_raw,

        MAX(
            CASE
                WHEN lab.labnameid = 100086
                    THEN lab.labresult
            END
        ) AS paco2_raw

    FROM tmp_eicu_l24_basic AS b

    INNER JOIN eicu_crd.lab AS lab
        ON lab.patientunitstayid = b.patientunitstayid
       AND lab.labresultoffset BETWEEN -720 AND 1440
       AND lab.labnameid IN (100090, 100086)

    WHERE lab.labresult IS NOT NULL

    GROUP BY
        b.uniquepid,
        b.patienthealthsystemstayid,
        b.patientunitstayid,
        lab.labresultoffset
)

SELECT
    uniquepid,
    patienthealthsystemstayid,
    patientunitstayid,
    offset_min,

    CASE
        WHEN ph_raw BETWEEN 6.8 AND 7.8
            THEN ph_raw
        ELSE NULL
    END AS ph,

    CASE
        WHEN paco2_raw BETWEEN 10 AND 200
            THEN paco2_raw
        ELSE NULL
    END AS paco2

FROM abg_raw

WHERE ph_raw BETWEEN 6.8 AND 7.8
  AND paco2_raw BETWEEN 10 AND 200;

CREATE INDEX tmp_eicu_l24_abg_events_stay_time_idx
    ON tmp_eicu_l24_abg_events (
        patientunitstayid,
        offset_min
    );

ANALYZE tmp_eicu_l24_abg_events;


-- =========================================================
-- STEP 4. Select the eligibility-defining paired ABG
--
-- Window: ICU -12 h through ICU +6 h.
-- Select the closest complete pair first, then apply the
-- hypercapnic-acidosis thresholds.
-- =========================================================

CREATE TEMP TABLE tmp_eicu_l24_eligibility_bg
ON COMMIT PRESERVE ROWS AS

SELECT *

FROM (

    SELECT DISTINCT ON (b.patientunitstayid)

        b.uniquepid,
        b.patienthealthsystemstayid,
        b.patientunitstayid,

        b.age,
        b.gender,
        b.female,

        b.unitdischargeoffset,
        b.hospitaldischargeoffset,
        b.unitdischargestatus,
        b.hospitaldischargestatus,

        a.offset_min AS eligibility_bg_offset_min,
        a.ph AS eligibility_ph,
        a.paco2 AS eligibility_pco2,

        CASE
            WHEN a.offset_min < 0 THEN 'pre_icu'
            WHEN a.offset_min = 0 THEN 'at_icu'
            ELSE 'post_icu'
        END AS eligibility_bg_position,

        ROUND((a.offset_min / 60.0)::numeric, 3)
            AS eligibility_hours_from_icu

    FROM tmp_eicu_l24_basic AS b

    INNER JOIN tmp_eicu_l24_abg_events AS a
        ON a.patientunitstayid = b.patientunitstayid

    WHERE a.offset_min BETWEEN -720 AND 360

    ORDER BY
        b.patientunitstayid,
        ABS(a.offset_min) ASC,
        a.offset_min ASC

) AS selected_bg

WHERE eligibility_ph < 7.35
  AND eligibility_pco2 > 45;

CREATE UNIQUE INDEX tmp_eicu_l24_eligibility_bg_stay_idx
    ON tmp_eicu_l24_eligibility_bg (patientunitstayid);

CREATE INDEX tmp_eicu_l24_eligibility_bg_healthstay_idx
    ON tmp_eicu_l24_eligibility_bg (patienthealthsystemstayid);

ANALYZE tmp_eicu_l24_eligibility_bg;


-- =========================================================
-- STEP 5. Construct the common eligible 24-hour landmark cohort
--
-- At offset +1440 minutes, the patient must remain in the ICU
-- and remain hospitalized.
-- =========================================================

CREATE TEMP TABLE tmp_eicu_l24_cohort
ON COMMIT PRESERVE ROWS AS

SELECT
    b.uniquepid,
    b.patienthealthsystemstayid,
    b.patientunitstayid,

    b.age,
    b.gender,
    b.female,

    b.eligibility_bg_offset_min,
    b.eligibility_bg_position,
    b.eligibility_hours_from_icu,
    b.eligibility_ph,
    b.eligibility_pco2,

    b.unitdischargeoffset,
    b.hospitaldischargeoffset,
    b.unitdischargestatus,
    b.hospitaldischargestatus,

    CASE
        WHEN
               LOWER(TRIM(COALESCE(b.hospitaldischargestatus, '')))
                   LIKE '%expired%'
            OR LOWER(TRIM(COALESCE(b.hospitaldischargestatus, '')))
                   LIKE '%dead%'
            OR LOWER(TRIM(COALESCE(b.hospitaldischargestatus, '')))
                   LIKE '%deceased%'
        THEN 1
        ELSE 0
    END::integer AS hospital_death_flag,

    360::integer AS m12_vital_window_start_min,
    720::integer AS earlier_information_cutoff_min,
    720::integer AS m24_vital_window_start_min,
    1440::integer AS later_information_cutoff_min,
    1440::integer AS landmark_offset_min,
    -360::integer AS laboratory_window_start_min,

    12::integer AS earlier_information_cutoff_hour,
    24::integer AS later_information_cutoff_hour,
    24::integer AS landmark_hour

FROM tmp_eicu_l24_eligibility_bg AS b

WHERE b.unitdischargeoffset IS NOT NULL
  AND b.unitdischargeoffset > 1440
  AND (
        b.hospitaldischargeoffset IS NULL
        OR b.hospitaldischargeoffset > 1440
      );

CREATE UNIQUE INDEX tmp_eicu_l24_cohort_stay_idx
    ON tmp_eicu_l24_cohort (patientunitstayid);

CREATE INDEX tmp_eicu_l24_cohort_healthstay_idx
    ON tmp_eicu_l24_cohort (patienthealthsystemstayid);

ANALYZE tmp_eicu_l24_cohort;


-- =========================================================

-- ============================================================================
-- SOURCE QC 1. Original bedside vital observations 0..1440 min.
-- Use both monitor and intermittent BP for a source-side audit. No raw
-- aggregate here is silently substituted for the score-table inputs.
-- ============================================================================
CREATE TEMP TABLE tmp_eicu_bv2_raw_vital_events ON COMMIT PRESERVE ROWS AS
SELECT vp.patientunitstayid, vp.observationoffset AS observationoffset_min,
       CASE WHEN vp.heartrate BETWEEN 20 AND 250 THEN vp.heartrate::numeric END AS hr,
       CASE WHEN vp.temperature BETWEEN 25 AND 45 THEN vp.temperature::numeric END AS tempc,
       CASE WHEN vp.systemicsystolic BETWEEN 20 AND 280 THEN vp.systemicsystolic::numeric END AS sbp,
       CASE WHEN vp.systemicmean BETWEEN 20 AND 250 THEN vp.systemicmean::numeric END AS map,
       'vitalperiodic'::text AS source
FROM eicu_crd.vitalperiodic vp
INNER JOIN tmp_eicu_l24_cohort c ON c.patientunitstayid=vp.patientunitstayid
WHERE vp.observationoffset BETWEEN 0 AND 1440
UNION ALL
SELECT va.patientunitstayid, va.observationoffset AS observationoffset_min,
       NULL::numeric AS hr, NULL::numeric AS tempc,
       CASE WHEN va.noninvasivesystolic BETWEEN 20 AND 280 THEN va.noninvasivesystolic::numeric END,
       CASE WHEN va.noninvasivemean BETWEEN 20 AND 250 THEN va.noninvasivemean::numeric END,
       'vitalaperiodic'::text AS source
FROM eicu_crd.vitalaperiodic va
INNER JOIN tmp_eicu_l24_cohort c ON c.patientunitstayid=va.patientunitstayid
WHERE va.observationoffset BETWEEN 0 AND 1440;
CREATE INDEX tmp_eicu_bv2_raw_vital_events_idx ON tmp_eicu_bv2_raw_vital_events(patientunitstayid);
ANALYZE tmp_eicu_bv2_raw_vital_events;

CREATE TEMP TABLE tmp_eicu_bv2_raw_vitals ON COMMIT PRESERVE ROWS AS
SELECT c.patientunitstayid,
       COUNT(v.hr)::integer AS raw_hr_n_0_24h,
       MIN(v.hr) AS raw_hr_min_0_24h, MAX(v.hr) AS raw_hr_max_0_24h,
       COUNT(v.tempc)::integer AS raw_temp_n_0_24h,
       MIN(v.tempc) AS raw_temp_min_0_24h, MAX(v.tempc) AS raw_temp_max_0_24h,
       COUNT(v.sbp)::integer AS raw_sbp_n_0_24h,
       MIN(v.sbp) AS raw_sbp_min_0_24h, MAX(v.sbp) AS raw_sbp_max_0_24h,
       COUNT(v.map)::integer AS raw_map_n_0_24h,
       MIN(v.map) AS raw_map_min_0_24h
FROM tmp_eicu_l24_cohort c
LEFT JOIN tmp_eicu_bv2_raw_vital_events v ON v.patientunitstayid=c.patientunitstayid
GROUP BY c.patientunitstayid;
CREATE UNIQUE INDEX tmp_eicu_bv2_raw_vitals_idx ON tmp_eicu_bv2_raw_vitals(patientunitstayid);
ANALYZE tmp_eicu_bv2_raw_vitals;

-- ============================================================================
-- SOURCE QC 2. First-24h original laboratory observations (per-lab extrema).
-- Standard eICU lab labels; these are a cross-check, not a replacement for
-- upstream first-day score-table values without verifying processing rules.
-- ============================================================================
CREATE TEMP TABLE tmp_eicu_bv2_raw_labs ON COMMIT PRESERVE ROWS AS
WITH labs AS (
    SELECT l.patientunitstayid, LOWER(BTRIM(l.labname)) AS lname, l.labresult::numeric AS val
    FROM eicu_crd.lab l
    INNER JOIN tmp_eicu_l24_cohort c ON c.patientunitstayid=l.patientunitstayid
    WHERE l.labresultoffset BETWEEN 0 AND 1440
      AND l.labresult IS NOT NULL
      AND LOWER(BTRIM(l.labname)) IN (
          'bun','wbc x 1000','potassium','sodium','bicarbonate','total co2',
          'total bilirubin','platelets x 1000','creatinine'
      )
)
SELECT c.patientunitstayid,
       MIN(l.val) FILTER (WHERE lname='bun' AND val BETWEEN 1 AND 280) AS raw_bun_min_0_24h,
       MAX(l.val) FILTER (WHERE lname='bun' AND val BETWEEN 1 AND 280) AS raw_bun_max_0_24h,
       MIN(l.val) FILTER (WHERE lname='wbc x 1000' AND val>0 AND val<=100) AS raw_wbc_min_0_24h,
       MAX(l.val) FILTER (WHERE lname='wbc x 1000' AND val>0 AND val<=100) AS raw_wbc_max_0_24h,
       MIN(l.val) FILTER (WHERE lname='potassium' AND val BETWEEN 0.05 AND 12) AS raw_k_min_0_24h,
       MAX(l.val) FILTER (WHERE lname='potassium' AND val BETWEEN 0.05 AND 12) AS raw_k_max_0_24h,
       MIN(l.val) FILTER (WHERE lname='sodium' AND val BETWEEN 90 AND 215) AS raw_na_min_0_24h,
       MAX(l.val) FILTER (WHERE lname='sodium' AND val BETWEEN 90 AND 215) AS raw_na_max_0_24h,
       MIN(l.val) FILTER (WHERE lname IN ('bicarbonate','total co2') AND val BETWEEN 0 AND 80) AS raw_hco3_min_0_24h,
       MAX(l.val) FILTER (WHERE lname IN ('bicarbonate','total co2') AND val BETWEEN 0 AND 80) AS raw_hco3_max_0_24h,
       MAX(l.val) FILTER (WHERE lname='total bilirubin' AND val BETWEEN 0 AND 100) AS raw_bilirubin_max_0_24h,
       MIN(l.val) FILTER (WHERE lname='platelets x 1000' AND val>0 AND val<=2000) AS raw_platelet_min_0_24h,
       MAX(l.val) FILTER (WHERE lname='creatinine' AND val BETWEEN 0.1 AND 28.28) AS raw_creatinine_max_0_24h,
       COUNT(*) FILTER (WHERE lname='creatinine' AND val BETWEEN 0.1 AND 28.28)::integer AS raw_creatinine_n_0_24h
FROM tmp_eicu_l24_cohort c
LEFT JOIN labs l ON l.patientunitstayid=c.patientunitstayid
GROUP BY c.patientunitstayid;
CREATE UNIQUE INDEX tmp_eicu_bv2_raw_labs_idx ON tmp_eicu_bv2_raw_labs(patientunitstayid);
ANALYZE tmp_eicu_bv2_raw_labs;

-- SOURCE QC 3. Independent APACHE first-day components (no observation offset
-- in apacheapsvar): these are first-day summaries, NOT exact-timed measurements.
CREATE TEMP TABLE tmp_eicu_bv2_apache ON COMMIT PRESERVE ROWS AS
SELECT c.patientunitstayid, a.apacheapsvarid,
       a.intubated AS apache_intubated_at_worst_abg,
       a.vent AS apache_vent_at_worst_rr,
       a.pao2::numeric AS apache_pao2,
       a.fio2::numeric AS apache_fio2_raw,
       CASE WHEN a.fio2>1 AND a.fio2<=100 THEN a.fio2/100.0
            WHEN a.fio2 BETWEEN 0.20 AND 1 THEN a.fio2 END AS apache_fio2_fraction,
       CASE WHEN a.pao2>0 AND
                       (a.fio2>1 AND a.fio2<=100 OR a.fio2 BETWEEN 0.20 AND 1)
            THEN a.pao2/NULLIF(CASE WHEN a.fio2>1 THEN a.fio2/100.0 ELSE a.fio2 END,0)
       END AS apache_pf_ratio,
       a.eyes AS apache_eyes, a.motor AS apache_motor,
       a.verbal AS apache_verbal, a.meds AS apache_meds,
       CASE WHEN COALESCE(a.meds,0)=0
                 AND a.eyes BETWEEN 1 AND 4 AND a.motor BETWEEN 1 AND 6
                 AND a.verbal BETWEEN 1 AND 5
            THEN (a.eyes + a.motor + a.verbal)::integer END AS apache_gcs,
       CASE WHEN COALESCE(a.meds,0)=1 THEN 1 ELSE 0 END::integer AS apache_gcs_unscorable_due_to_meds
FROM tmp_eicu_l24_cohort c
LEFT JOIN eicu_crd.apacheapsvar a ON a.patientunitstayid=c.patientunitstayid;
CREATE UNIQUE INDEX tmp_eicu_bv2_apache_idx ON tmp_eicu_bv2_apache(patientunitstayid);
ANALYZE tmp_eicu_bv2_apache;

/* =========================================================================
   10. Relevant vasoactive infusion records during ICU hours 0-24

   drugRate is varchar in eICU. Units are normally embedded in drugName.
   We retain the original fields and parse numeric values conservatively.
   ========================================================================= */

CREATE TEMP TABLE tmp_eicu_stage3b_vaso_raw
ON COMMIT PRESERVE ROWS AS
SELECT
    c.patientunitstayid,

    id.infusiondrugid,
    id.infusionoffset,
    id.drugname,
    id.drugrate,
    id.infusionrate,
    id.patientweight,

    CASE
        WHEN LOWER(COALESCE(id.drugname, '')) LIKE '%norepinephrine%'
          OR LOWER(COALESCE(id.drugname, '')) LIKE '%noradrenaline%'
          OR LOWER(COALESCE(id.drugname, '')) LIKE '%levophed%'
            THEN 'norepinephrine'

        WHEN (
                 LOWER(COALESCE(id.drugname, '')) LIKE '%epinephrine%'
              OR LOWER(COALESCE(id.drugname, '')) LIKE '%adrenaline%'
             )
         AND LOWER(COALESCE(id.drugname, '')) NOT LIKE '%norepinephrine%'
         AND LOWER(COALESCE(id.drugname, '')) NOT LIKE '%noradrenaline%'
            THEN 'epinephrine'

        WHEN LOWER(COALESCE(id.drugname, '')) LIKE '%dopamine%'
            THEN 'dopamine'

        WHEN LOWER(COALESCE(id.drugname, '')) LIKE '%dobutamine%'
            THEN 'dobutamine'

        ELSE NULL
    END AS sofa_drug,

    CASE
        WHEN TRIM(COALESCE(id.drugrate, ''))
                 ~ '^[+-]?([0-9]+([.][0-9]*)?|[.][0-9]+)$'
            THEN TRIM(id.drugrate)::numeric
        ELSE NULL
    END AS drugrate_numeric,

    CASE
        WHEN TRIM(COALESCE(id.infusionrate, ''))
                 ~ '^[+-]?([0-9]+([.][0-9]*)?|[.][0-9]+)$'
            THEN TRIM(id.infusionrate)::numeric
        ELSE NULL
    END AS infusionrate_numeric,

    CASE
        WHEN TRIM(COALESCE(id.patientweight, ''))
                 ~ '^[+]?[0-9]+([.][0-9]+)?$'
         AND TRIM(id.patientweight)::numeric BETWEEN 20 AND 400
            THEN TRIM(id.patientweight)::numeric
        ELSE NULL
    END AS patientweight_kg

FROM tmp_eicu_l24_cohort AS c

INNER JOIN eicu_crd.infusiondrug AS id
    ON id.patientunitstayid = c.patientunitstayid
   AND id.infusionoffset BETWEEN 0 AND 1440

WHERE
       LOWER(COALESCE(id.drugname, '')) LIKE '%norepinephrine%'
    OR LOWER(COALESCE(id.drugname, '')) LIKE '%noradrenaline%'
    OR LOWER(COALESCE(id.drugname, '')) LIKE '%levophed%'
    OR LOWER(COALESCE(id.drugname, '')) LIKE '%epinephrine%'
    OR LOWER(COALESCE(id.drugname, '')) LIKE '%adrenaline%'
    OR LOWER(COALESCE(id.drugname, '')) LIKE '%dopamine%'
    OR LOWER(COALESCE(id.drugname, '')) LIKE '%dobutamine%';

CREATE INDEX tmp_eicu_stage3b_vaso_raw_stay_idx
    ON tmp_eicu_stage3b_vaso_raw (patientunitstayid, infusionoffset);

ANALYZE tmp_eicu_stage3b_vaso_raw;


/* =========================================================================
   11. Normalize vasoactive rates to mcg/kg/min when possible

   Common unit patterns handled from drugName:
     mcg/kg/min
     mcg/min
     mg/kg/min
     mg/min
     mcg/kg/hr or mcg/kg/hour
     mcg/hr or mcg/hour
     mg/kg/hr or mg/kg/hour
     mg/hr or mg/hour

   For non-weight-normalized rates, patientWeight is required.
   ========================================================================= */

CREATE TEMP TABLE tmp_eicu_stage3b_vaso_normalized
ON COMMIT PRESERVE ROWS AS
SELECT
    v.*,

    CASE
        WHEN v.sofa_drug IS NULL
            THEN NULL

        WHEN v.drugrate_numeric IS NOT NULL
         AND v.drugrate_numeric > 0
            THEN 1

        WHEN v.drugrate_numeric IS NULL
         AND v.infusionrate_numeric IS NOT NULL
         AND v.infusionrate_numeric > 0
            THEN 1

        ELSE 0
    END::integer AS active_infusion_flag,

    CASE
        WHEN v.drugrate_numeric IS NULL
          OR v.drugrate_numeric <= 0
            THEN NULL

        /* already mcg/kg/min */
        WHEN LOWER(v.drugname) ~ 'mcg[ ]*/[ ]*kg[ ]*/[ ]*(min|minute)'
            THEN v.drugrate_numeric

        /* mcg/min -> divide by kg */
        WHEN LOWER(v.drugname) ~ 'mcg[ ]*/[ ]*(min|minute)'
         AND v.patientweight_kg IS NOT NULL
            THEN v.drugrate_numeric / v.patientweight_kg

        /* mg/kg/min -> mcg/kg/min */
        WHEN LOWER(v.drugname) ~ 'mg[ ]*/[ ]*kg[ ]*/[ ]*(min|minute)'
            THEN v.drugrate_numeric * 1000.0

        /* mg/min -> mcg/kg/min */
        WHEN LOWER(v.drugname) ~ 'mg[ ]*/[ ]*(min|minute)'
         AND v.patientweight_kg IS NOT NULL
            THEN v.drugrate_numeric * 1000.0 / v.patientweight_kg

        /* mcg/kg/hr -> mcg/kg/min */
        WHEN LOWER(v.drugname) ~ 'mcg[ ]*/[ ]*kg[ ]*/[ ]*(hr|hour)'
            THEN v.drugrate_numeric / 60.0

        /* mcg/hr -> mcg/kg/min */
        WHEN LOWER(v.drugname) ~ 'mcg[ ]*/[ ]*(hr|hour)'
         AND v.patientweight_kg IS NOT NULL
            THEN v.drugrate_numeric / 60.0 / v.patientweight_kg

        /* mg/kg/hr -> mcg/kg/min */
        WHEN LOWER(v.drugname) ~ 'mg[ ]*/[ ]*kg[ ]*/[ ]*(hr|hour)'
            THEN v.drugrate_numeric * 1000.0 / 60.0

        /* mg/hr -> mcg/kg/min */
        WHEN LOWER(v.drugname) ~ 'mg[ ]*/[ ]*(hr|hour)'
         AND v.patientweight_kg IS NOT NULL
            THEN v.drugrate_numeric * 1000.0 / 60.0 / v.patientweight_kg

        ELSE NULL
    END AS rate_mcg_kg_min,

    CASE
        WHEN v.drugrate_numeric IS NOT NULL
         AND v.drugrate_numeric > 0
         AND (
                LOWER(v.drugname) ~ 'mcg[ ]*/[ ]*kg[ ]*/[ ]*(min|minute)'
             OR LOWER(v.drugname) ~ 'mg[ ]*/[ ]*kg[ ]*/[ ]*(min|minute)'
             OR LOWER(v.drugname) ~ 'mcg[ ]*/[ ]*kg[ ]*/[ ]*(hr|hour)'
             OR LOWER(v.drugname) ~ 'mg[ ]*/[ ]*kg[ ]*/[ ]*(hr|hour)'
             OR (
                    LOWER(v.drugname) ~ 'mcg[ ]*/[ ]*(min|minute)'
                    AND v.patientweight_kg IS NOT NULL
                )
             OR (
                    LOWER(v.drugname) ~ 'mg[ ]*/[ ]*(min|minute)'
                    AND v.patientweight_kg IS NOT NULL
                )
             OR (
                    LOWER(v.drugname) ~ 'mcg[ ]*/[ ]*(hr|hour)'
                    AND v.patientweight_kg IS NOT NULL
                )
             OR (
                    LOWER(v.drugname) ~ 'mg[ ]*/[ ]*(hr|hour)'
                    AND v.patientweight_kg IS NOT NULL
                )
             )
            THEN 1
        ELSE 0
    END::integer AS rate_normalized_flag

FROM tmp_eicu_stage3b_vaso_raw AS v;

CREATE INDEX tmp_eicu_stage3b_vaso_normalized_stay_idx
    ON tmp_eicu_stage3b_vaso_normalized (patientunitstayid, sofa_drug);

ANALYZE tmp_eicu_stage3b_vaso_normalized;


/* =========================================================================
   12. Collapse vasoactive records to one row per stay
   ========================================================================= */

CREATE TEMP TABLE tmp_eicu_stage3b_vaso_summary
ON COMMIT PRESERVE ROWS AS
SELECT
    c.patientunitstayid,

    COUNT(v.infusiondrugid)::integer
        AS sofa_vaso_record_n_0_24h,

    COUNT(*) FILTER (
        WHERE v.active_infusion_flag = 1
    )::integer AS sofa_vaso_active_record_n_0_24h,

    COUNT(*) FILTER (
        WHERE v.active_infusion_flag = 1
          AND v.rate_normalized_flag = 1
    )::integer AS sofa_vaso_rate_normalized_record_n_0_24h,

    COUNT(*) FILTER (
        WHERE v.active_infusion_flag = 1
          AND COALESCE(v.rate_normalized_flag, 0) = 0
    )::integer AS sofa_vaso_rate_unresolved_active_n_0_24h,

    MAX(
        CASE
            WHEN v.sofa_drug = 'dopamine'
             AND v.active_infusion_flag = 1
                THEN 1 ELSE 0
        END
    )::integer AS dopamine_any_0_24h,

    MAX(
        CASE
            WHEN v.sofa_drug = 'dobutamine'
             AND v.active_infusion_flag = 1
                THEN 1 ELSE 0
        END
    )::integer AS dobutamine_any_0_24h,

    MAX(
        CASE
            WHEN v.sofa_drug = 'epinephrine'
             AND v.active_infusion_flag = 1
                THEN 1 ELSE 0
        END
    )::integer AS epinephrine_any_0_24h,

    MAX(
        CASE
            WHEN v.sofa_drug = 'norepinephrine'
             AND v.active_infusion_flag = 1
                THEN 1 ELSE 0
        END
    )::integer AS norepinephrine_any_0_24h,

    MAX(v.rate_mcg_kg_min) FILTER (
        WHERE v.sofa_drug = 'dopamine'
          AND v.active_infusion_flag = 1
    ) AS dopamine_max_mcg_kg_min_0_24h,

    MAX(v.rate_mcg_kg_min) FILTER (
        WHERE v.sofa_drug = 'dobutamine'
          AND v.active_infusion_flag = 1
    ) AS dobutamine_max_mcg_kg_min_0_24h,

    MAX(v.rate_mcg_kg_min) FILTER (
        WHERE v.sofa_drug = 'epinephrine'
          AND v.active_infusion_flag = 1
    ) AS epinephrine_max_mcg_kg_min_0_24h,

    MAX(v.rate_mcg_kg_min) FILTER (
        WHERE v.sofa_drug = 'norepinephrine'
          AND v.active_infusion_flag = 1
    ) AS norepinephrine_max_mcg_kg_min_0_24h

FROM tmp_eicu_l24_cohort AS c

LEFT JOIN tmp_eicu_stage3b_vaso_normalized AS v
    ON v.patientunitstayid = c.patientunitstayid

GROUP BY
    c.patientunitstayid;

CREATE UNIQUE INDEX tmp_eicu_stage3b_vaso_summary_stay_idx
    ON tmp_eicu_stage3b_vaso_summary (patientunitstayid);

ANALYZE tmp_eicu_stage3b_vaso_summary;



-- ============================================================================
-- SCORE INPUTS: preserve local first-day physiological values and ALL
-- comparators; NO local total contributes to any re-scored component.
-- ============================================================================
CREATE TEMP TABLE tmp_eicu_bv2_inputs ON COMMIT PRESERVE ROWS AS
SELECT c.uniquepid,c.patienthealthsystemstayid,c.patientunitstayid,
       c.age,c.female,c.hospital_death_flag,
       c.earlier_information_cutoff_min,c.later_information_cutoff_min,
       c.landmark_offset_min,
       0::integer AS nominal_firstday_start_min,
       1440::integer AS nominal_firstday_end_min,
       s.sapsii_score::integer AS sapsii_local_total,
       f.sofa_score::integer AS sofa_local_total,
       o.oasis::integer AS oasis_local_total,
       o.oasis_prob AS oasis_source_probability_qc_only,
       (s.patientunitstayid IS NOT NULL)::integer AS sapsii_source_row_found,
       (f.patientunitstayid IS NOT NULL)::integer AS sofa_source_row_found,
       (o.patientunitstayid IS NOT NULL)::integer AS oasis_source_row_found,
       s.age::numeric AS saps_age,s.heartrate_min::numeric AS saps_hr_min,
       s.heartrate_max::numeric AS saps_hr_max,
       s.sysbp_min::numeric AS saps_sbp_min,s.sysbp_max::numeric AS saps_sbp_max,
       s.tempc_min::numeric AS saps_tempc_min,s.tempc_max::numeric AS saps_tempc_max,
       s.pao2fio2_vent_min::numeric AS saps_vent_pf_min,
       s.urineoutput::numeric AS saps_urineoutput,
       s.bun_max::numeric AS saps_bun_max,
       s.wbc_min::numeric AS saps_wbc_min,s.wbc_max::numeric AS saps_wbc_max,
       s.potassium_min::numeric AS saps_k_min,s.potassium_max::numeric AS saps_k_max,
       s.sodium_min::numeric AS saps_na_min,s.sodium_max::numeric AS saps_na_max,
       s.bicarbonate_min::numeric AS saps_hco3_min,
       s.bilirubin_max::numeric AS saps_bili_max,
       s.gcs::numeric AS saps_gcs,
       s.aids::integer AS saps_aids,s.hem::integer AS saps_hem,
       s.mets::integer AS saps_mets,
       s.admissiontype::text AS saps_admissiontype,
       f.pao2fio2_vent_min::numeric AS sofa_vent_pf_min,
       f.pao2fio2_novent_min::numeric AS sofa_novent_pf_min,
       f.platelet_min::numeric AS sofa_platelet_min,
       f.bilirubin_max::numeric AS sofa_bili_max,
       f.meanbp_min::numeric AS sofa_map_min,
       f.rate_dopamine_max::numeric AS sofa_dopa_max,
       f.rate_dobutamine_max::numeric AS sofa_dobut_max,
       f.rate_epinephrine_max::numeric AS sofa_epi_max,
       f.rate_norepinephrine_max::numeric AS sofa_norepi_max,
       f.mingcs::numeric AS sofa_gcs_min,
       f.creatinine_max::numeric AS sofa_creatinine_max,
       f.urineoutput::numeric AS sofa_urineoutput,
       o.pre_icu_los_oasis,o.age_oasis,o.gcs_oasis,
       o.heartrate_oasis,o.map_oasis,o.respiratoryrate_oasis,
       o.temperature_oasis,o.urineoutput_oasis,o.vent_oasis,
       o.electivesurgery_oasis,
       rv.raw_hr_n_0_24h,rv.raw_hr_min_0_24h,rv.raw_hr_max_0_24h,
       rv.raw_temp_n_0_24h,rv.raw_temp_min_0_24h,rv.raw_temp_max_0_24h,
       rv.raw_sbp_n_0_24h,rv.raw_sbp_min_0_24h,rv.raw_sbp_max_0_24h,
       rv.raw_map_n_0_24h,rv.raw_map_min_0_24h,
       rl.raw_bun_min_0_24h,rl.raw_bun_max_0_24h,
       rl.raw_wbc_min_0_24h,rl.raw_wbc_max_0_24h,
       rl.raw_k_min_0_24h,rl.raw_k_max_0_24h,
       rl.raw_na_min_0_24h,rl.raw_na_max_0_24h,
       rl.raw_hco3_min_0_24h,rl.raw_hco3_max_0_24h,
       rl.raw_bilirubin_max_0_24h,rl.raw_platelet_min_0_24h,
       rl.raw_creatinine_max_0_24h,rl.raw_creatinine_n_0_24h,
       ap.apacheapsvarid,ap.apache_intubated_at_worst_abg,
       ap.apache_vent_at_worst_rr,ap.apache_pao2,
       ap.apache_fio2_raw,ap.apache_fio2_fraction,ap.apache_pf_ratio,
       ap.apache_eyes,ap.apache_motor,ap.apache_verbal,ap.apache_meds,
       ap.apache_gcs,ap.apache_gcs_unscorable_due_to_meds,
       va.sofa_vaso_record_n_0_24h,
       va.sofa_vaso_active_record_n_0_24h,
       va.sofa_vaso_rate_normalized_record_n_0_24h,
       va.sofa_vaso_rate_unresolved_active_n_0_24h,
       va.dopamine_any_0_24h,va.dobutamine_any_0_24h,
       va.epinephrine_any_0_24h,va.norepinephrine_any_0_24h,
       va.dopamine_max_mcg_kg_min_0_24h,
       va.dobutamine_max_mcg_kg_min_0_24h,
       va.epinephrine_max_mcg_kg_min_0_24h,
       va.norepinephrine_max_mcg_kg_min_0_24h
FROM tmp_eicu_l24_cohort c
LEFT JOIN eicu_crd_derived.sapsii s ON s.patientunitstayid=c.patientunitstayid
LEFT JOIN eicu_crd_derived.sofa f ON f.patientunitstayid=c.patientunitstayid
LEFT JOIN eicu_crd_derived.pivoted_oasis o ON o.patientunitstayid=c.patientunitstayid
LEFT JOIN tmp_eicu_bv2_raw_vitals rv ON rv.patientunitstayid=c.patientunitstayid
LEFT JOIN tmp_eicu_bv2_raw_labs rl ON rl.patientunitstayid=c.patientunitstayid
LEFT JOIN tmp_eicu_bv2_apache ap ON ap.patientunitstayid=c.patientunitstayid
LEFT JOIN tmp_eicu_stage3b_vaso_summary va ON va.patientunitstayid=c.patientunitstayid;
CREATE UNIQUE INDEX tmp_eicu_bv2_inputs_idx ON tmp_eicu_bv2_inputs(patientunitstayid);
ANALYZE tmp_eicu_bv2_inputs;

-- ============================================================================
-- Independent published scoring rules on RAW physiologic component inputs.
-- NULL = input not observed; no missing->0 applied here.
-- ============================================================================
CREATE TEMP TABLE tmp_eicu_bv2_components ON COMMIT PRESERVE ROWS AS
SELECT v.*,
       (CASE WHEN saps_age IS NULL THEN NULL WHEN saps_age<40 THEN 0 WHEN saps_age<60 THEN 7 WHEN saps_age<70 THEN 12 WHEN saps_age<75 THEN 15 WHEN saps_age<80 THEN 16 ELSE 18 END)::integer AS saps_age_points,
       (CASE WHEN saps_hr_min IS NULL OR saps_hr_max IS NULL THEN NULL WHEN saps_hr_min<40 THEN 11 WHEN saps_hr_max>=160 THEN 7 WHEN saps_hr_max>=120 THEN 4 WHEN saps_hr_min<70 THEN 2 ELSE 0 END)::integer AS saps_hr_points,
       (CASE WHEN saps_sbp_min IS NULL OR saps_sbp_max IS NULL THEN NULL WHEN saps_sbp_min<70 THEN 13 WHEN saps_sbp_min<100 THEN 5 WHEN saps_sbp_max>=200 THEN 2 ELSE 0 END)::integer AS saps_sbp_points,
       (CASE WHEN saps_tempc_max IS NULL THEN NULL WHEN saps_tempc_max>=39 THEN 3 ELSE 0 END)::integer AS saps_temp_points,
       (CASE WHEN saps_vent_pf_min IS NULL THEN NULL WHEN saps_vent_pf_min<100 THEN 11 WHEN saps_vent_pf_min<200 THEN 9 ELSE 6 END)::integer AS saps_pf_points,
       (CASE WHEN saps_urineoutput IS NULL THEN NULL WHEN saps_urineoutput<500 THEN 11 WHEN saps_urineoutput<1000 THEN 4 ELSE 0 END)::integer AS saps_uo_points,
       (CASE WHEN saps_bun_max IS NULL THEN NULL WHEN saps_bun_max<28 THEN 0 WHEN saps_bun_max<84 THEN 6 ELSE 10 END)::integer AS saps_bun_points,
       (CASE WHEN saps_wbc_min IS NULL OR saps_wbc_max IS NULL THEN NULL WHEN saps_wbc_min<1 THEN 12 WHEN saps_wbc_max>=20 THEN 3 ELSE 0 END)::integer AS saps_wbc_points,
       (CASE WHEN saps_k_min IS NULL OR saps_k_max IS NULL THEN NULL WHEN saps_k_min<3 OR saps_k_max>=5 THEN 3 ELSE 0 END)::integer AS saps_k_points,
       (CASE WHEN saps_na_min IS NULL OR saps_na_max IS NULL THEN NULL WHEN saps_na_min<125 THEN 5 WHEN saps_na_max>=145 THEN 1 ELSE 0 END)::integer AS saps_na_points,
       (CASE WHEN saps_hco3_min IS NULL THEN NULL WHEN saps_hco3_min<15 THEN 6 WHEN saps_hco3_min<20 THEN 3 ELSE 0 END)::integer AS saps_hco3_points,
       (CASE WHEN saps_bili_max IS NULL THEN NULL WHEN saps_bili_max<4 THEN 0 WHEN saps_bili_max<6 THEN 4 ELSE 9 END)::integer AS saps_bili_points,
       (CASE WHEN saps_gcs IS NULL OR saps_gcs<3 OR saps_gcs>15 THEN NULL WHEN saps_gcs<6 THEN 26 WHEN saps_gcs<9 THEN 13 WHEN saps_gcs<11 THEN 7 WHEN saps_gcs<14 THEN 5 ELSE 0 END)::integer AS saps_gcs_points,
       (CASE WHEN saps_aids=1 THEN 17 WHEN saps_hem=1 THEN 10 WHEN saps_mets=1 THEN 9 WHEN saps_aids IS NULL AND saps_hem IS NULL AND saps_mets IS NULL THEN NULL ELSE 0 END)::integer AS saps_comorb_points,
       (CASE WHEN saps_admissiontype='ScheduledSurgical' THEN 0 WHEN saps_admissiontype='Medical' THEN 6 WHEN saps_admissiontype='UnscheduledSurgical' THEN 8 ELSE NULL END)::integer AS saps_admission_points,
       (CASE WHEN sofa_vent_pf_min<100 THEN 4 WHEN sofa_vent_pf_min<200 THEN 3 WHEN LEAST(sofa_vent_pf_min,sofa_novent_pf_min)<300 THEN 2 WHEN LEAST(sofa_vent_pf_min,sofa_novent_pf_min)<400 THEN 1 WHEN sofa_vent_pf_min IS NULL AND sofa_novent_pf_min IS NULL THEN NULL ELSE 0 END)::integer AS sofa_respiratory_points,
       (CASE WHEN sofa_platelet_min IS NULL THEN NULL WHEN sofa_platelet_min<20 THEN 4 WHEN sofa_platelet_min<50 THEN 3 WHEN sofa_platelet_min<100 THEN 2 WHEN sofa_platelet_min<150 THEN 1 ELSE 0 END)::integer AS sofa_coag_points,
       (CASE WHEN sofa_bili_max IS NULL THEN NULL WHEN sofa_bili_max>=12 THEN 4 WHEN sofa_bili_max>=6 THEN 3 WHEN sofa_bili_max>=2 THEN 2 WHEN sofa_bili_max>=1.2 THEN 1 ELSE 0 END)::integer AS sofa_liver_points,
       (CASE WHEN sofa_dopa_max>15 OR sofa_epi_max>0.1 OR sofa_norepi_max>0.1 THEN 4 WHEN sofa_dopa_max>5 OR sofa_epi_max>0 OR sofa_norepi_max>0 THEN 3 WHEN sofa_dopa_max>0 OR sofa_dobut_max>0 THEN 2 WHEN sofa_map_min<70 THEN 1 WHEN sofa_map_min IS NULL THEN NULL ELSE 0 END)::integer AS sofa_cardio_points,
       (CASE WHEN sofa_gcs_min IS NULL OR sofa_gcs_min<3 OR sofa_gcs_min>15 THEN NULL WHEN sofa_gcs_min<6 THEN 4 WHEN sofa_gcs_min<10 THEN 3 WHEN sofa_gcs_min<13 THEN 2 WHEN sofa_gcs_min<15 THEN 1 ELSE 0 END)::integer AS sofa_cns_points,
       (CASE WHEN sofa_creatinine_max>=5 OR sofa_urineoutput<200 THEN 4 WHEN sofa_creatinine_max>=3.5 OR sofa_urineoutput<500 THEN 3 WHEN sofa_creatinine_max>=2 THEN 2 WHEN sofa_creatinine_max>=1.2 THEN 1 WHEN sofa_creatinine_max IS NULL AND sofa_urineoutput IS NULL THEN NULL ELSE 0 END)::integer AS sofa_renal_points
FROM tmp_eicu_bv2_inputs v;
CREATE UNIQUE INDEX tmp_eicu_bv2_components_idx ON tmp_eicu_bv2_components(patientunitstayid);
ANALYZE tmp_eicu_bv2_components;

-- ============================================================================
-- ADDITIONAL SOURCE-LEVEL FULL SOFA AUDIT (not the primary re-scored total).
-- 0-24h native eICU labs, vital signs and infusion drug records;
-- first-day APACHE summary for P/F and GCS (exact observation time unavailable);
-- SOFA urine volume still uses the local firstday score input because a
-- validated independent urine flow-sheet reconstruction is out of scope.
-- Missing raw components are visible and counted; source-level summary is
-- an exploratory triangulation, NOT automatically the formal benchmark.
-- ============================================================================
DROP TABLE IF EXISTS pg_temp.tmp_eicu_bv2_source_sofa;
CREATE TEMP TABLE tmp_eicu_bv2_source_sofa ON COMMIT PRESERVE ROWS AS
WITH raw_components AS (
 SELECT v.patientunitstayid,
   CASE WHEN v.apache_pf_ratio IS NULL THEN NULL
        WHEN COALESCE(v.apache_intubated_at_worst_abg,0)=1 AND v.apache_pf_ratio<100 THEN 4
        WHEN COALESCE(v.apache_intubated_at_worst_abg,0)=1 AND v.apache_pf_ratio<200 THEN 3
        WHEN v.apache_pf_ratio<300 THEN 2
        WHEN v.apache_pf_ratio<400 THEN 1 ELSE 0 END::integer AS src_sofa_resp_points,
   CASE WHEN v.raw_platelet_min_0_24h IS NULL THEN NULL
        WHEN v.raw_platelet_min_0_24h<20 THEN 4
        WHEN v.raw_platelet_min_0_24h<50 THEN 3
        WHEN v.raw_platelet_min_0_24h<100 THEN 2
        WHEN v.raw_platelet_min_0_24h<150 THEN 1 ELSE 0 END::integer AS src_sofa_coag_points,
   CASE WHEN v.raw_bilirubin_max_0_24h IS NULL THEN NULL
        WHEN v.raw_bilirubin_max_0_24h>=12 THEN 4
        WHEN v.raw_bilirubin_max_0_24h>=6 THEN 3
        WHEN v.raw_bilirubin_max_0_24h>=2 THEN 2
        WHEN v.raw_bilirubin_max_0_24h>=1.2 THEN 1 ELSE 0 END::integer AS src_sofa_liver_points,
   CASE WHEN v.dopamine_max_mcg_kg_min_0_24h>15
              OR v.epinephrine_max_mcg_kg_min_0_24h>0.1
              OR v.norepinephrine_max_mcg_kg_min_0_24h>0.1 THEN 4
        WHEN v.dopamine_max_mcg_kg_min_0_24h>5
              OR COALESCE(v.epinephrine_any_0_24h,0)=1
              OR COALESCE(v.norepinephrine_any_0_24h,0)=1 THEN 3
        WHEN COALESCE(v.dopamine_any_0_24h,0)=1
              OR COALESCE(v.dobutamine_any_0_24h,0)=1 THEN 2
        WHEN v.raw_map_min_0_24h<70 THEN 1
        WHEN v.raw_map_min_0_24h IS NULL THEN NULL ELSE 0 END::integer AS src_sofa_cardio_points,
   CASE WHEN v.apache_gcs IS NULL THEN NULL
        WHEN v.apache_gcs<6 THEN 4
        WHEN v.apache_gcs<10 THEN 3
        WHEN v.apache_gcs<13 THEN 2
        WHEN v.apache_gcs<15 THEN 1 ELSE 0 END::integer AS src_sofa_cns_points,
   CASE WHEN v.raw_creatinine_max_0_24h>=5 OR v.sofa_urineoutput<200 THEN 4
        WHEN v.raw_creatinine_max_0_24h>=3.5 OR v.sofa_urineoutput<500 THEN 3
        WHEN v.raw_creatinine_max_0_24h>=2 THEN 2
        WHEN v.raw_creatinine_max_0_24h>=1.2 THEN 1
        WHEN v.raw_creatinine_max_0_24h IS NULL
         AND v.sofa_urineoutput IS NULL THEN NULL ELSE 0 END::integer AS src_sofa_renal_points
 FROM tmp_eicu_bv2_inputs v
)
SELECT rc.*,
   (COALESCE(src_sofa_resp_points,0)+COALESCE(src_sofa_coag_points,0)
     +COALESCE(src_sofa_liver_points,0)+COALESCE(src_sofa_cardio_points,0)
     +COALESCE(src_sofa_cns_points,0)+COALESCE(src_sofa_renal_points,0))::integer
        AS src_sofa_full_proxy_total,
   ((src_sofa_resp_points IS NOT NULL)::integer
    +(src_sofa_coag_points IS NOT NULL)::integer
    +(src_sofa_liver_points IS NOT NULL)::integer
    +(src_sofa_cardio_points IS NOT NULL)::integer
    +(src_sofa_cns_points IS NOT NULL)::integer
    +(src_sofa_renal_points IS NOT NULL)::integer)::integer
        AS src_sofa_component_observed_n
FROM raw_components rc;
CREATE UNIQUE INDEX tmp_eicu_bv2_source_sofa_idx ON tmp_eicu_bv2_source_sofa(patientunitstayid);
ANALYZE tmp_eicu_bv2_source_sofa;

-- ============================================================================
-- Final totals / audit indicators. Missing components are zero ONLY here.
-- Compare against source stored scores; 55 SAPS II temp cases and ~217 SOFA
-- discrepancies identified in earlier B audit are EXPECTED DIAGNOSTICS,
-- not pass/fail assertions. Confirm actual counts from EICU-B-v2 export.
-- ============================================================================
CREATE TEMP TABLE tmp_eicu_bv2_final ON COMMIT PRESERVE ROWS AS
WITH recalc AS (
 SELECT d.*,
       CASE WHEN d.sapsii_source_row_found=1 THEN (COALESCE(saps_age_points,0) +
           COALESCE(saps_hr_points,0) +
           COALESCE(saps_sbp_points,0) +
           COALESCE(saps_temp_points,0) +
           COALESCE(saps_pf_points,0) +
           COALESCE(saps_uo_points,0) +
           COALESCE(saps_bun_points,0) +
           COALESCE(saps_wbc_points,0) +
           COALESCE(saps_k_points,0) +
           COALESCE(saps_na_points,0) +
           COALESCE(saps_hco3_points,0) +
           COALESCE(saps_bili_points,0) +
           COALESCE(saps_gcs_points,0) +
           COALESCE(saps_comorb_points,0) +
           COALESCE(saps_admission_points,0))::integer ELSE NULL END AS sapsii_recalculated,
       CASE WHEN d.sofa_source_row_found=1 THEN (COALESCE(sofa_respiratory_points,0) +
           COALESCE(sofa_coag_points,0) +
           COALESCE(sofa_liver_points,0) +
           COALESCE(sofa_cardio_points,0) +
           COALESCE(sofa_cns_points,0) +
           COALESCE(sofa_renal_points,0))::integer ELSE NULL END AS full_sofa_recalculated,
       (CASE WHEN saps_age_points IS NOT NULL THEN 1 ELSE 0 END + CASE WHEN saps_hr_points IS NOT NULL THEN 1 ELSE 0 END + CASE WHEN saps_sbp_points IS NOT NULL THEN 1 ELSE 0 END + CASE WHEN saps_temp_points IS NOT NULL THEN 1 ELSE 0 END + CASE WHEN saps_pf_points IS NOT NULL THEN 1 ELSE 0 END + CASE WHEN saps_uo_points IS NOT NULL THEN 1 ELSE 0 END + CASE WHEN saps_bun_points IS NOT NULL THEN 1 ELSE 0 END + CASE WHEN saps_wbc_points IS NOT NULL THEN 1 ELSE 0 END + CASE WHEN saps_k_points IS NOT NULL THEN 1 ELSE 0 END + CASE WHEN saps_na_points IS NOT NULL THEN 1 ELSE 0 END + CASE WHEN saps_hco3_points IS NOT NULL THEN 1 ELSE 0 END + CASE WHEN saps_bili_points IS NOT NULL THEN 1 ELSE 0 END + CASE WHEN saps_gcs_points IS NOT NULL THEN 1 ELSE 0 END + CASE WHEN saps_comorb_points IS NOT NULL THEN 1 ELSE 0 END + CASE WHEN saps_admission_points IS NOT NULL THEN 1 ELSE 0 END)::integer AS sapsii_observed_component_n,
       (CASE WHEN sofa_respiratory_points IS NOT NULL THEN 1 ELSE 0 END + CASE WHEN sofa_coag_points IS NOT NULL THEN 1 ELSE 0 END + CASE WHEN sofa_liver_points IS NOT NULL THEN 1 ELSE 0 END + CASE WHEN sofa_cardio_points IS NOT NULL THEN 1 ELSE 0 END + CASE WHEN sofa_cns_points IS NOT NULL THEN 1 ELSE 0 END + CASE WHEN sofa_renal_points IS NOT NULL THEN 1 ELSE 0 END)::integer AS sofa_observed_component_n,
       CASE WHEN d.oasis_source_row_found=1 THEN (COALESCE(pre_icu_los_oasis,0) +
           COALESCE(age_oasis,0) +
           COALESCE(gcs_oasis,0) +
           COALESCE(heartrate_oasis,0) +
           COALESCE(map_oasis,0) +
           COALESCE(respiratoryrate_oasis,0) +
           COALESCE(temperature_oasis,0) +
           COALESCE(urineoutput_oasis,0) +
           COALESCE(vent_oasis,0) +
           COALESCE(electivesurgery_oasis,0))::integer ELSE NULL END AS oasis_component_sum_qc
 FROM tmp_eicu_bv2_components d
)
SELECT r.*,
       z.src_sofa_resp_points,z.src_sofa_coag_points,z.src_sofa_liver_points,
       z.src_sofa_cardio_points,z.src_sofa_cns_points,z.src_sofa_renal_points,
       z.src_sofa_full_proxy_total,z.src_sofa_component_observed_n,
       (z.src_sofa_full_proxy_total-r.full_sofa_recalculated)::integer AS source_sofa_proxy_minus_rescored_delta,
       (15-r.sapsii_observed_component_n)::integer AS sapsii_missing_component_n,
       (6-r.sofa_observed_component_n)::integer AS sofa_missing_component_n,
       (r.sapsii_recalculated-r.sapsii_local_total)::integer AS sapsii_delta_recalc_minus_local,
       (r.full_sofa_recalculated-r.sofa_local_total)::integer AS sofa_delta_recalc_minus_local,
       CASE WHEN r.sapsii_local_total IS NULL THEN NULL WHEN r.sapsii_recalculated=r.sapsii_local_total THEN 1 ELSE 0 END::integer AS sapsii_match_local_flag,
       CASE WHEN r.sofa_local_total IS NULL THEN NULL WHEN r.full_sofa_recalculated=r.sofa_local_total THEN 1 ELSE 0 END::integer AS sofa_match_local_flag,
       CASE WHEN r.oasis_local_total IS NULL THEN NULL WHEN r.oasis_component_sum_qc=r.oasis_local_total THEN 1 ELSE 0 END::integer AS oasis_match_local_flag,
       CASE WHEN r.saps_tempc_max>=39 THEN 1 ELSE 0 END::integer AS sapsii_39c_temp_flag,
       CASE WHEN r.sofa_vent_pf_min>=200 AND r.sofa_vent_pf_min<400 THEN 1 ELSE 0 END::integer AS sofa_vent_pf_200_399_flag,
       CASE WHEN r.sofa_norepi_max=0 THEN 1 ELSE 0 END::integer AS sofa_local_norepi_exact_zero_flag,
       CASE WHEN r.sofa_epi_max=0 THEN 1 ELSE 0 END::integer AS sofa_local_epi_exact_zero_flag,
       CASE WHEN r.saps_tempc_max IS DISTINCT FROM r.raw_temp_max_0_24h THEN 1 ELSE 0 END::integer AS sapsii_temp_vs_raw_extreme_diff_flag,
       CASE WHEN r.saps_bun_max IS DISTINCT FROM r.raw_bun_max_0_24h THEN 1 ELSE 0 END::integer AS sapsii_bun_vs_raw_extreme_diff_flag,
       CASE WHEN r.sofa_creatinine_max IS DISTINCT FROM r.raw_creatinine_max_0_24h THEN 1 ELSE 0 END::integer AS sofa_creatinine_vs_raw_extreme_diff_flag,
       CASE WHEN r.sofa_map_min IS DISTINCT FROM r.raw_map_min_0_24h THEN 1 ELSE 0 END::integer AS sofa_map_vs_raw_extreme_diff_flag,
       CASE WHEN r.sofa_norepi_max=0 AND r.norepinephrine_any_0_24h=0 THEN 1 ELSE 0 END::integer AS local_norepi_zero_and_no_active_raw_record_flag,
       CASE WHEN r.sapsii_recalculated BETWEEN 0 AND 163 THEN 1 ELSE 0 END::integer AS sapsii_in_range_flag,
       CASE WHEN r.full_sofa_recalculated BETWEEN 0 AND 24 THEN 1 ELSE 0 END::integer AS sofa_in_range_flag,
       'standard_point_rules_applied_to_local_firstday_physiology'::text AS reconstruction_type,
       'raw_0_24h_audit_is_separate;local_score_input_timestamps_not_verified'::text AS time_window_provenance_flag
FROM recalc r
LEFT JOIN tmp_eicu_bv2_source_sofa z ON z.patientunitstayid=r.patientunitstayid;
CREATE UNIQUE INDEX tmp_eicu_bv2_final_idx ON tmp_eicu_bv2_final(patientunitstayid);
ANALYZE tmp_eicu_bv2_final;

-- ONE result set. Each stay must match EICU-A1, and each component should
-- be audited before candidate scores are adopted for formal benchmarking.
SELECT * FROM tmp_eicu_bv2_final
ORDER BY uniquepid,patienthealthsystemstayid,patientunitstayid;
