-- ============================================================================
-- 01 | eICU-CRD: Primary landmark cohort and paired predictor extraction
-- Database: eICU-CRD v2.0 | PostgreSQL
-- Study: Comparative prognostic performance of later versus earlier clinical
-- information in ICU patients with COPD and documented hypercapnic acidosis.
--
-- Provenance: original EICU-01.txt, with the direct ICD diagnosis predicate
-- from the final revision EICU-A_Equal_Window.sql. The same predicate is used
-- in EICU-B-v2, C, D and E-v2. Other executable extraction rules are retained;
-- only temporary-table cleanup is additionally scoped to pg_temp.
-- Standalone: execute all statements in ONE database session.
--
-- Required relations (schema eicu_crd): diagnosis, patient, lab, vitalperiodic.
-- The historical import uses a local labnameid column (pH = 100090,
-- PaCO2 = 100086). A database without this column or with a different mapping
-- requires a verified equivalent import/mapping before executing the script.
-- BUN uses labname. No local diagnosis dictionary is required. The ICD change
-- alone does not establish portability to every unmodified eICU installation.
--
-- Output: one row per eligible 24-hour landmark ICU stay (63 columns).
-- Suggested local export: EICU-01.csv or EICU-01.xlsx, without a row limit.
-- GCS, IMV, hospitalid, race and CCI are obtained in companion modules; this
-- export alone is not the complete 94-column original R0 input workbook.
-- Expected on the study snapshot: 9,868 selected index stays; 5,695 with a
-- complete early paired blood gas; 2,504 with qualifying hypercapnic acidosis;
-- 2,112 unique landmark stays/patients; 249 primary 28-day post-landmark
-- in-hospital death events; 943 with a new complete blood-gas pair in (12,24] h.
-- These are QC targets, not instructions to force counts or modify data.
-- The existing revision R0 audit verified that the direct-ICD EICU-A cohort
-- matches all three original cohort identifiers. Recheck the new 01 export
-- against the original data and modules 02-11 before merging or modeling.
--
-- All offsets are minutes relative to ICU admission. The original chart/lab
-- offsets (not verified record-entry availability) determine inclusion in each
-- information window. Blood gases are paired by labresultoffset; arterial origin
-- is not independently verified. The original age fallback and NULL discharge
-- offset convention are retained. The 28-day endpoint is the primary outcome,
-- not 7-day or all-cause mortality. Unknown hospital discharge status is treated
-- as non-event in the historical primary outcome rule (22 in the original data).
-- The historical discharge indicator is not independently confirmed alive status.
--
-- Data governance: final output contains credentialed patient-level records.
-- Keep patient identifiers, local exports and intermediate data private; do not
-- commit them to a public repository. Only extraction code is shared.
-- ============================================================================

-- =========================================================
-- eICU COPD with documented early hypercapnic acidosis
-- Revised paired extraction for M12-L24 and M24-L24
-- in the common 24-hour landmark cohort
--
-- Model notation:
--   M12-L24 = model using information available through ICU +12 h,
--              fitted/evaluated in the ICU +24 h landmark risk set.
--   M24-L24 = model using information available through ICU +24 h,
--              fitted/evaluated in the same ICU +24 h risk set.
--
-- Eligibility-defining paired blood gas (historical ABG variable names):
--   Window: ICU -12 h through ICU +6 h.
--   1. pH and PaCO2 must be recorded at the same laboratory offset.
--   2. Select the closest complete pair to ICU admission.
--   3. If equally distant, select the earlier pair.
--   4. Apply pH < 7.35 and PaCO2 > 45 mmHg after selection.
--
-- Predictor rules:
--   pH and PaCO2:
--     latest complete paired ABG available by each cutoff.
--   Heart rate:
--     M12-L24 = median during (6, 12] h.
--     M24-L24 = median during (12, 24] h.
--   Respiratory rate:
--     latest valid value from ICU admission through each cutoff.
--   SpO2:
--     M12-L24 = median during (6, 12] h.
--     M24-L24 = median during (12, 24] h.
--   BUN:
--     latest valid value from ICU -6 h through each cutoff.
--
-- Blood-gas measurement-process variables:
--   number of complete pairs by 12 h and 24 h;
--   number/availability of new pairs during (12, 24] h;
--   time since the latest pair at each cutoff;
--   post-ICU paired-ABG availability;
--   carry-forward from 12 h to 24 h;
--   pH and PaCO2 change from the 12-h to 24-h information state.
--
-- Excluded from this script:
--   GCS, IMV, NIV, vasopressors, hemoglobin, WBC, and urine output.
--
-- Common landmark cohort:
--   Historical offset-based eligibility is implemented in Step 5.
--
-- Outcomes:
--   Primary: 28-day post-landmark in-hospital mortality.
--   Retained historical fields: 7-day post-landmark in-hospital mortality,
--   overall hospital mortality, and a 7-day discharge indicator.
-- =========================================================


-- Optional session settings
-- SET statement_timeout = 0;
-- SET jit = off;
-- SET work_mem = '256MB';


-- =========================================================
-- STEP 0. Remove only this script's temporary tables from previous runs
-- =========================================================

DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_final;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_bun_24h;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_bun_12h;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_bun_events;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_rr_last_24h;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_rr_last_12h;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_vitals;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_vital_events_m24_recent;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_vital_events_m12_recent;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_vital_events_all;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_bg_summary;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_cohort;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_eligibility_bg;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_abg_events;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_basic;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_l24_copd_stays;


-- =========================================================
-- STEP 1. Identify COPD-related ICU stays using direct ICD codes
--
-- Direct ICD definition used in all revision modules (EICU-A through E-v2):
--   COPD:   ICD-9-CM 491.20 or ICD-10-CM J44.9
--   AECOPD: ICD-9-CM 491.21 or ICD-10-CM J44.1
--
-- IMPORTANT:
--   * Only the legacy diagnosis-code predicate has been replaced.
--   * Matching remains at patientunitstayid level, exactly as in the original
--     EICU-01 extraction, so later index-stay/blood-gas/landmark rules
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
-- STEP 2. Select one index ICU stay per unique patient
-- before applying blood-gas eligibility
--
-- This preserves the established eICU cohort convention:
--   age 18-120;
--   unitvisitnumber = 1;
--   one ICU stay per uniquepid, using the smallest eligible patientunitstayid.
--   Historical age fallback: any nonnumeric or NULL age is mapped to 90;
--   this is not restricted to the masked age category. Preserve for replication.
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
-- Study-specific laboratory identifier mapping (local labnameid column):
-- pH labnameid:    100090
-- PaCO2 labnameid: 100086
-- Validate these identifiers in the local data import before running.
-- Same-offset pairing and MAX across duplicate values reproduce the original
-- extraction. Arterial origin cannot be independently verified here.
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
-- Preserve the historical eligibility predicate: unitdischargeoffset > 1440
-- and hospitaldischargeoffset is NULL or > 1440. A missing ICU offset is
-- ineligible; a missing hospital offset is allowed. Do not impose a new
-- death-status or offset filter here. Module 09 audits death and departures.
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
-- STEP 6. Select paired-ABG information states at +12 h and
-- +24 h and derive measurement-process variables
--
-- Update interval: (12, 24] h = offsets (720, 1440].
-- =========================================================

CREATE TEMP TABLE tmp_eicu_l24_bg_summary
ON COMMIT PRESERVE ROWS AS

WITH paired_abg AS (

    SELECT
        c.uniquepid,
        c.patienthealthsystemstayid,
        c.patientunitstayid,
        c.eligibility_bg_offset_min,
        c.earlier_information_cutoff_min,
        c.later_information_cutoff_min,

        a.offset_min,
        a.ph,
        a.paco2

    FROM tmp_eicu_l24_cohort AS c

    INNER JOIN tmp_eicu_l24_abg_events AS a
        ON a.patientunitstayid = c.patientunitstayid
       AND a.offset_min >= c.eligibility_bg_offset_min
       AND a.offset_min <= c.later_information_cutoff_min
),

abg_counts AS (

    SELECT
        patientunitstayid,

        COUNT(*) FILTER (
            WHERE offset_min <= earlier_information_cutoff_min
        )::integer AS paired_bg_n_by_12h,

        COUNT(*)::integer AS paired_bg_n_by_24h,

        COUNT(*) FILTER (
            WHERE offset_min > earlier_information_cutoff_min
              AND offset_min <= later_information_cutoff_min
        )::integer AS new_paired_bg_n_12_24h,

        MAX(
            CASE
                WHEN offset_min BETWEEN 0 AND earlier_information_cutoff_min
                    THEN 1
                ELSE 0
            END
        )::integer AS any_post_icu_paired_bg_by_12h,

        MAX(
            CASE
                WHEN offset_min BETWEEN 0 AND later_information_cutoff_min
                    THEN 1
                ELSE 0
            END
        )::integer AS any_post_icu_paired_bg_by_24h

    FROM paired_abg

    GROUP BY patientunitstayid
),

m12_latest AS (

    SELECT DISTINCT ON (patientunitstayid)

        patientunitstayid,
        offset_min AS m12_bg_offset_min,
        ph AS m12_ph,
        paco2 AS m12_pco2

    FROM paired_abg

    WHERE offset_min <= earlier_information_cutoff_min

    ORDER BY
        patientunitstayid,
        offset_min DESC
),

m24_latest AS (

    SELECT DISTINCT ON (patientunitstayid)

        patientunitstayid,
        offset_min AS m24_bg_offset_min,
        ph AS m24_ph,
        paco2 AS m24_pco2

    FROM paired_abg

    ORDER BY
        patientunitstayid,
        offset_min DESC
)

SELECT
    c.uniquepid,
    c.patienthealthsystemstayid,
    c.patientunitstayid,

    m12.m12_bg_offset_min,
    m12.m12_ph,
    m12.m12_pco2,

    m24.m24_bg_offset_min,
    m24.m24_ph,
    m24.m24_pco2,

    COALESCE(n.paired_bg_n_by_12h, 0)::integer
        AS paired_bg_n_by_12h,

    COALESCE(n.paired_bg_n_by_24h, 0)::integer
        AS paired_bg_n_by_24h,

    COALESCE(n.new_paired_bg_n_12_24h, 0)::integer
        AS new_paired_bg_n_12_24h,

    CASE
        WHEN COALESCE(n.new_paired_bg_n_12_24h, 0) > 0
            THEN 1
        ELSE 0
    END::integer AS new_paired_bg_available_12_24h,

    ROUND(
        (
            (c.earlier_information_cutoff_min - m12.m12_bg_offset_min)
            / 60.0
        )::numeric,
        3
    ) AS hours_since_latest_paired_bg_at_12h,

    ROUND(
        (
            (c.later_information_cutoff_min - m24.m24_bg_offset_min)
            / 60.0
        )::numeric,
        3
    ) AS hours_since_latest_paired_bg_at_24h,

    COALESCE(n.any_post_icu_paired_bg_by_12h, 0)::integer
        AS any_post_icu_paired_bg_by_12h,

    COALESCE(n.any_post_icu_paired_bg_by_24h, 0)::integer
        AS any_post_icu_paired_bg_by_24h,

    CASE
        WHEN m12.m12_bg_offset_min = c.eligibility_bg_offset_min
            THEN 1
        ELSE 0
    END::integer AS m12_bg_same_as_eligibility_bg,

    CASE
        WHEN m24.m24_bg_offset_min = c.eligibility_bg_offset_min
            THEN 1
        ELSE 0
    END::integer AS m24_bg_same_as_eligibility_bg,

    CASE
        WHEN COALESCE(n.new_paired_bg_n_12_24h, 0) = 0
            THEN 1
        ELSE 0
    END::integer AS m24_bg_carried_forward_from_12h,

    m24.m24_ph - m12.m12_ph
        AS ph_change_12_to_24h,

    m24.m24_pco2 - m12.m12_pco2
        AS pco2_change_12_to_24h

FROM tmp_eicu_l24_cohort AS c

LEFT JOIN m12_latest AS m12
    ON m12.patientunitstayid = c.patientunitstayid

LEFT JOIN m24_latest AS m24
    ON m24.patientunitstayid = c.patientunitstayid

LEFT JOIN abg_counts AS n
    ON n.patientunitstayid = c.patientunitstayid;

CREATE UNIQUE INDEX tmp_eicu_l24_bg_summary_stay_idx
    ON tmp_eicu_l24_bg_summary (patientunitstayid);

ANALYZE tmp_eicu_l24_bg_summary;


-- =========================================================
-- STEP 7. Extract all vital-sign events from ICU admission
-- through +24 h
--
-- Source: vitalperiodic
-- =========================================================

CREATE TEMP TABLE tmp_eicu_l24_vital_events_all
ON COMMIT PRESERVE ROWS AS

SELECT
    c.patientunitstayid,
    vp.observationoffset::integer AS offset_min,

    CASE
        WHEN vp.heartrate BETWEEN 20 AND 250
            THEN vp.heartrate::numeric
        ELSE NULL
    END AS heart_rate,

    CASE
        WHEN vp.respiration BETWEEN 2 AND 80
            THEN vp.respiration::numeric
        ELSE NULL
    END AS resp_rate,

    CASE
        WHEN vp.sao2 BETWEEN 30 AND 100
            THEN vp.sao2::numeric
        ELSE NULL
    END AS spo2

FROM tmp_eicu_l24_cohort AS c

INNER JOIN eicu_crd.vitalperiodic AS vp
    ON vp.patientunitstayid = c.patientunitstayid
   AND vp.observationoffset BETWEEN 0 AND 1440

WHERE vp.heartrate IS NOT NULL
   OR vp.respiration IS NOT NULL
   OR vp.sao2 IS NOT NULL;

CREATE INDEX tmp_eicu_l24_vital_events_all_stay_time_idx
    ON tmp_eicu_l24_vital_events_all (
        patientunitstayid,
        offset_min
    );

ANALYZE tmp_eicu_l24_vital_events_all;


-- =========================================================
-- STEP 8. Restrict HR and SpO2 to model-specific,
-- non-overlapping information windows
--
-- M12-L24: offsets (360, 720] = (6, 12] h.
-- M24-L24: offsets (720, 1440] = (12, 24] h.
-- =========================================================

CREATE TEMP TABLE tmp_eicu_l24_vital_events_m12_recent
ON COMMIT PRESERVE ROWS AS

SELECT
    v.patientunitstayid,
    v.offset_min,
    v.heart_rate,
    v.spo2

FROM tmp_eicu_l24_vital_events_all AS v

WHERE v.offset_min > 360
  AND v.offset_min <= 720
  AND (
        v.heart_rate IS NOT NULL
        OR v.spo2 IS NOT NULL
      );

CREATE INDEX tmp_eicu_l24_vital_events_m12_recent_stay_time_idx
    ON tmp_eicu_l24_vital_events_m12_recent (
        patientunitstayid,
        offset_min
    );

ANALYZE tmp_eicu_l24_vital_events_m12_recent;


CREATE TEMP TABLE tmp_eicu_l24_vital_events_m24_recent
ON COMMIT PRESERVE ROWS AS

SELECT
    v.patientunitstayid,
    v.offset_min,
    v.heart_rate,
    v.spo2

FROM tmp_eicu_l24_vital_events_all AS v

WHERE v.offset_min > 720
  AND v.offset_min <= 1440
  AND (
        v.heart_rate IS NOT NULL
        OR v.spo2 IS NOT NULL
      );

CREATE INDEX tmp_eicu_l24_vital_events_m24_recent_stay_time_idx
    ON tmp_eicu_l24_vital_events_m24_recent (
        patientunitstayid,
        offset_min
    );

ANALYZE tmp_eicu_l24_vital_events_m24_recent;


-- =========================================================
-- STEP 9. Calculate M12-L24 and M24-L24 HR/SpO2 medians
-- and respiratory-rate counts
-- =========================================================

CREATE TEMP TABLE tmp_eicu_l24_vitals
ON COMMIT PRESERVE ROWS AS

WITH m12_recent_summary AS (

    SELECT
        patientunitstayid,

        PERCENTILE_CONT(0.5) WITHIN GROUP (
            ORDER BY heart_rate
        ) FILTER (
            WHERE heart_rate IS NOT NULL
        ) AS m12_hr_median_6_12h,

        COUNT(heart_rate)::integer
            AS m12_hr_n_6_12h,

        PERCENTILE_CONT(0.5) WITHIN GROUP (
            ORDER BY spo2
        ) FILTER (
            WHERE spo2 IS NOT NULL
        ) AS m12_spo2_median_6_12h,

        COUNT(spo2)::integer
            AS m12_spo2_n_6_12h

    FROM tmp_eicu_l24_vital_events_m12_recent

    GROUP BY patientunitstayid
),

m24_recent_summary AS (

    SELECT
        patientunitstayid,

        PERCENTILE_CONT(0.5) WITHIN GROUP (
            ORDER BY heart_rate
        ) FILTER (
            WHERE heart_rate IS NOT NULL
        ) AS m24_hr_median_12_24h,

        COUNT(heart_rate)::integer
            AS m24_hr_n_12_24h,

        PERCENTILE_CONT(0.5) WITHIN GROUP (
            ORDER BY spo2
        ) FILTER (
            WHERE spo2 IS NOT NULL
        ) AS m24_spo2_median_12_24h,

        COUNT(spo2)::integer
            AS m24_spo2_n_12_24h

    FROM tmp_eicu_l24_vital_events_m24_recent

    GROUP BY patientunitstayid
),

rr_counts AS (

    SELECT
        patientunitstayid,

        COUNT(resp_rate) FILTER (
            WHERE offset_min <= 720
        )::integer AS m12_rr_n_by_12h,

        COUNT(resp_rate)::integer
            AS m24_rr_n_by_24h

    FROM tmp_eicu_l24_vital_events_all

    GROUP BY patientunitstayid
)

SELECT
    c.patientunitstayid,

    m12.m12_hr_median_6_12h,
    COALESCE(m12.m12_hr_n_6_12h, 0)::integer
        AS m12_hr_n_6_12h,

    m12.m12_spo2_median_6_12h,
    COALESCE(m12.m12_spo2_n_6_12h, 0)::integer
        AS m12_spo2_n_6_12h,

    m24.m24_hr_median_12_24h,
    COALESCE(m24.m24_hr_n_12_24h, 0)::integer
        AS m24_hr_n_12_24h,

    m24.m24_spo2_median_12_24h,
    COALESCE(m24.m24_spo2_n_12_24h, 0)::integer
        AS m24_spo2_n_12_24h,

    COALESCE(r.m12_rr_n_by_12h, 0)::integer
        AS m12_rr_n_by_12h,

    COALESCE(r.m24_rr_n_by_24h, 0)::integer
        AS m24_rr_n_by_24h

FROM tmp_eicu_l24_cohort AS c

LEFT JOIN m12_recent_summary AS m12
    ON m12.patientunitstayid = c.patientunitstayid

LEFT JOIN m24_recent_summary AS m24
    ON m24.patientunitstayid = c.patientunitstayid

LEFT JOIN rr_counts AS r
    ON r.patientunitstayid = c.patientunitstayid;

CREATE UNIQUE INDEX tmp_eicu_l24_vitals_stay_idx
    ON tmp_eicu_l24_vitals (patientunitstayid);

ANALYZE tmp_eicu_l24_vitals;


-- =========================================================
-- STEP 10. Select latest respiratory rate by +12 h and +24 h
--
-- If multiple records have the same latest offset, retain the
-- larger value to make the result deterministic.
-- =========================================================

CREATE TEMP TABLE tmp_eicu_l24_rr_last_12h
ON COMMIT PRESERVE ROWS AS

WITH latest_rr AS (

    SELECT DISTINCT ON (patientunitstayid)

        patientunitstayid,
        resp_rate AS m12_rr_last_by_12h,
        offset_min AS m12_rr_last_offset_min

    FROM tmp_eicu_l24_vital_events_all

    WHERE resp_rate IS NOT NULL
      AND offset_min <= 720

    ORDER BY
        patientunitstayid,
        offset_min DESC,
        resp_rate DESC
)

SELECT
    c.patientunitstayid,
    r.m12_rr_last_by_12h,
    r.m12_rr_last_offset_min

FROM tmp_eicu_l24_cohort AS c

LEFT JOIN latest_rr AS r
    ON r.patientunitstayid = c.patientunitstayid;

CREATE UNIQUE INDEX tmp_eicu_l24_rr_last_12h_stay_idx
    ON tmp_eicu_l24_rr_last_12h (patientunitstayid);

ANALYZE tmp_eicu_l24_rr_last_12h;


CREATE TEMP TABLE tmp_eicu_l24_rr_last_24h
ON COMMIT PRESERVE ROWS AS

WITH latest_rr AS (

    SELECT DISTINCT ON (patientunitstayid)

        patientunitstayid,
        resp_rate AS m24_rr_last_by_24h,
        offset_min AS m24_rr_last_offset_min

    FROM tmp_eicu_l24_vital_events_all

    WHERE resp_rate IS NOT NULL

    ORDER BY
        patientunitstayid,
        offset_min DESC,
        resp_rate DESC
)

SELECT
    c.patientunitstayid,
    r.m24_rr_last_by_24h,
    r.m24_rr_last_offset_min

FROM tmp_eicu_l24_cohort AS c

LEFT JOIN latest_rr AS r
    ON r.patientunitstayid = c.patientunitstayid;

CREATE UNIQUE INDEX tmp_eicu_l24_rr_last_24h_stay_idx
    ON tmp_eicu_l24_rr_last_24h (patientunitstayid);

ANALYZE tmp_eicu_l24_rr_last_24h;


-- =========================================================
-- STEP 11. Extract valid BUN measurements from ICU -6 h
-- through ICU +24 h
-- =========================================================

CREATE TEMP TABLE tmp_eicu_l24_bun_events
ON COMMIT PRESERVE ROWS AS

SELECT
    c.patientunitstayid,
    lab.labresultoffset::integer AS offset_min,
    lab.labresult::numeric AS bun

FROM tmp_eicu_l24_cohort AS c

INNER JOIN eicu_crd.lab AS lab
    ON lab.patientunitstayid = c.patientunitstayid
   AND lab.labresultoffset BETWEEN -360 AND 1440

WHERE lab.labresult IS NOT NULL
  AND lab.labresult BETWEEN 1 AND 300
  AND (
           LOWER(TRIM(COALESCE(lab.labname, ''))) IN (
               'bun',
               'blood urea nitrogen'
           )
        OR LOWER(TRIM(COALESCE(lab.labname, '')))
               LIKE '%blood urea nitrogen%'
      );

CREATE INDEX tmp_eicu_l24_bun_events_stay_time_idx
    ON tmp_eicu_l24_bun_events (
        patientunitstayid,
        offset_min
    );

ANALYZE tmp_eicu_l24_bun_events;


-- =========================================================
-- STEP 12. Select latest BUN by +12 h and +24 h
-- =========================================================

CREATE TEMP TABLE tmp_eicu_l24_bun_12h
ON COMMIT PRESERVE ROWS AS

WITH bun_ranked AS (

    SELECT
        patientunitstayid,
        offset_min,
        bun,

        COUNT(*) OVER (
            PARTITION BY patientunitstayid
        )::integer AS m12_bun_n_by_12h

    FROM tmp_eicu_l24_bun_events

    WHERE offset_min <= 720
),

latest_bun AS (

    SELECT DISTINCT ON (patientunitstayid)

        patientunitstayid,
        bun AS m12_bun_last_by_12h,
        offset_min AS m12_bun_last_offset_min,
        m12_bun_n_by_12h

    FROM bun_ranked

    ORDER BY
        patientunitstayid,
        offset_min DESC,
        bun DESC
)

SELECT
    c.patientunitstayid,
    b.m12_bun_last_by_12h,
    b.m12_bun_last_offset_min,
    COALESCE(b.m12_bun_n_by_12h, 0)::integer
        AS m12_bun_n_by_12h

FROM tmp_eicu_l24_cohort AS c

LEFT JOIN latest_bun AS b
    ON b.patientunitstayid = c.patientunitstayid;

CREATE UNIQUE INDEX tmp_eicu_l24_bun_12h_stay_idx
    ON tmp_eicu_l24_bun_12h (patientunitstayid);

ANALYZE tmp_eicu_l24_bun_12h;


CREATE TEMP TABLE tmp_eicu_l24_bun_24h
ON COMMIT PRESERVE ROWS AS

WITH bun_ranked AS (

    SELECT
        patientunitstayid,
        offset_min,
        bun,

        COUNT(*) OVER (
            PARTITION BY patientunitstayid
        )::integer AS m24_bun_n_by_24h

    FROM tmp_eicu_l24_bun_events
),

latest_bun AS (

    SELECT DISTINCT ON (patientunitstayid)

        patientunitstayid,
        bun AS m24_bun_last_by_24h,
        offset_min AS m24_bun_last_offset_min,
        m24_bun_n_by_24h

    FROM bun_ranked

    ORDER BY
        patientunitstayid,
        offset_min DESC,
        bun DESC
)

SELECT
    c.patientunitstayid,
    b.m24_bun_last_by_24h,
    b.m24_bun_last_offset_min,
    COALESCE(b.m24_bun_n_by_24h, 0)::integer
        AS m24_bun_n_by_24h

FROM tmp_eicu_l24_cohort AS c

LEFT JOIN latest_bun AS b
    ON b.patientunitstayid = c.patientunitstayid;

CREATE UNIQUE INDEX tmp_eicu_l24_bun_24h_stay_idx
    ON tmp_eicu_l24_bun_24h (patientunitstayid);

ANALYZE tmp_eicu_l24_bun_24h;


-- =========================================================
-- STEP 13. Assemble the final paired M12-L24 and M24-L24
-- non-GCS/non-support dataset
-- =========================================================

CREATE TEMP TABLE tmp_eicu_l24_final
ON COMMIT PRESERVE ROWS AS

SELECT
    c.uniquepid,
    c.patienthealthsystemstayid,
    c.patientunitstayid,

    c.earlier_information_cutoff_hour,
    c.later_information_cutoff_hour,
    c.landmark_hour,

    COUNT(*) OVER ()::integer AS cohort_n_qc,

    -- Fixed predictors shared by both models
    c.age,
    c.gender,
    c.female,

    -- M12-L24 predictors
    bg.m12_ph,
    bg.m12_pco2,
    v.m12_hr_median_6_12h,
    rr12.m12_rr_last_by_12h,
    v.m12_spo2_median_6_12h,
    bun12.m12_bun_last_by_12h,

    -- M24-L24 predictors
    bg.m24_ph,
    bg.m24_pco2,
    v.m24_hr_median_12_24h,
    rr24.m24_rr_last_by_24h,
    v.m24_spo2_median_12_24h,
    bun24.m24_bun_last_by_24h,

    -- Eligibility-defining paired ABG retained for audit/QC
    c.eligibility_bg_offset_min,
    c.eligibility_bg_position,
    c.eligibility_hours_from_icu,
    c.eligibility_ph,
    c.eligibility_pco2,

    -- Blood-gas timing and measurement-process variables
    bg.m12_bg_offset_min,
    bg.m24_bg_offset_min,
    bg.paired_bg_n_by_12h,
    bg.paired_bg_n_by_24h,
    bg.new_paired_bg_n_12_24h,
    bg.new_paired_bg_available_12_24h,
    bg.hours_since_latest_paired_bg_at_12h,
    bg.hours_since_latest_paired_bg_at_24h,
    bg.any_post_icu_paired_bg_by_12h,
    bg.any_post_icu_paired_bg_by_24h,
    bg.m12_bg_same_as_eligibility_bg,
    bg.m24_bg_same_as_eligibility_bg,
    bg.m24_bg_carried_forward_from_12h,
    bg.ph_change_12_to_24h,
    bg.pco2_change_12_to_24h,

    -- Vital-sign quality-control variables
    v.m12_hr_n_6_12h,
    rr12.m12_rr_last_offset_min,
    v.m12_rr_n_by_12h,
    v.m12_spo2_n_6_12h,

    v.m24_hr_n_12_24h,
    rr24.m24_rr_last_offset_min,
    v.m24_rr_n_by_24h,
    v.m24_spo2_n_12_24h,

    -- BUN timing and counts
    bun12.m12_bun_last_offset_min,
    bun12.m12_bun_n_by_12h,
    bun24.m24_bun_last_offset_min,
    bun24.m24_bun_n_by_24h,

    -- Landmark and discharge audit fields
    c.landmark_offset_min,
    c.unitdischargeoffset,
    c.hospitaldischargeoffset,
    c.unitdischargestatus,
    c.hospitaldischargestatus,

    -- Additional historical outcome (not primary): in-hospital death within 7 days after +24 h
    CASE
        WHEN c.hospital_death_flag = 1
         AND c.hospitaldischargeoffset IS NOT NULL
         AND c.hospitaldischargeoffset > c.landmark_offset_min
         AND c.hospitaldischargeoffset
             <= c.landmark_offset_min + 10080
        THEN 1
        ELSE 0
    END::integer AS death_7d_after_landmark,

    -- Primary outcome: in-hospital death within 28 days after +24 h
    CASE
        WHEN c.hospital_death_flag = 1
         AND c.hospitaldischargeoffset IS NOT NULL
         AND c.hospitaldischargeoffset > c.landmark_offset_min
         AND c.hospitaldischargeoffset
             <= c.landmark_offset_min + 40320
        THEN 1
        ELSE 0
    END::integer AS death_28d_after_landmark,

    c.hospital_death_flag::integer AS hospital_mortality,

    -- Historical discharge indicator (not confirmed alive if discharge status is unknown)
    CASE
        WHEN c.hospital_death_flag = 0
         AND c.hospitaldischargeoffset IS NOT NULL
         AND c.hospitaldischargeoffset > c.landmark_offset_min
         AND c.hospitaldischargeoffset
             <= c.landmark_offset_min + 10080
        THEN 1
        ELSE 0
    END::integer AS discharged_alive_within_7d

FROM tmp_eicu_l24_cohort AS c

LEFT JOIN tmp_eicu_l24_bg_summary AS bg
    ON bg.patientunitstayid = c.patientunitstayid

LEFT JOIN tmp_eicu_l24_vitals AS v
    ON v.patientunitstayid = c.patientunitstayid

LEFT JOIN tmp_eicu_l24_rr_last_12h AS rr12
    ON rr12.patientunitstayid = c.patientunitstayid

LEFT JOIN tmp_eicu_l24_rr_last_24h AS rr24
    ON rr24.patientunitstayid = c.patientunitstayid

LEFT JOIN tmp_eicu_l24_bun_12h AS bun12
    ON bun12.patientunitstayid = c.patientunitstayid

LEFT JOIN tmp_eicu_l24_bun_24h AS bun24
    ON bun24.patientunitstayid = c.patientunitstayid;

CREATE UNIQUE INDEX tmp_eicu_l24_final_stay_idx
    ON tmp_eicu_l24_final (patientunitstayid);

ANALYZE tmp_eicu_l24_final;


-- =========================================================
-- STEP 14. Final output
-- =========================================================

SELECT
    *

FROM tmp_eicu_l24_final

ORDER BY
    uniquepid,
    patienthealthsystemstayid,
    patientunitstayid;

-- ============================================================================
-- Optional local QC (run separately in the SAME session, after export).
-- These queries are comments so the main script still returns one result set.
-- Inspect actual counts; investigate discrepancies rather than editing data.
-- ============================================================================
-- SELECT COUNT(*) AS index_n FROM pg_temp.tmp_eicu_l24_basic; -- 9868
-- SELECT COUNT(DISTINCT patientunitstayid) AS complete_early_pair_n
-- FROM pg_temp.tmp_eicu_l24_abg_events
-- WHERE offset_min BETWEEN -720 AND 360; -- 5695
-- SELECT COUNT(*) AS qualifying_acidosis_n
-- FROM pg_temp.tmp_eicu_l24_eligibility_bg; -- 2504
-- SELECT COUNT(*) AS landmark_n,
--        COUNT(DISTINCT uniquepid) AS unique_patients,
--        COUNT(DISTINCT patienthealthsystemstayid) AS unique_hospital_stays,
--        COUNT(DISTINCT patientunitstayid) AS unique_icu_stays,
--        SUM(death_28d_after_landmark) AS primary_deaths,
--        SUM(hospital_mortality) AS all_hospital_deaths,
--        SUM(new_paired_bg_available_12_24h) AS new_paired_bg_n
-- FROM pg_temp.tmp_eicu_l24_final;
-- Expected: 2112, 2112, 2112, 2112, 249, 255, 943.
-- SELECT COUNT(*) FILTER (WHERE m12_ph IS NULL OR m12_pco2 IS NULL) AS m12_bg_missing,
--        COUNT(*) FILTER (WHERE m24_ph IS NULL OR m24_pco2 IS NULL) AS m24_bg_missing,
--        COUNT(*) FILTER (WHERE m12_hr_median_6_12h IS NULL) AS m12_hr_missing,
--        COUNT(*) FILTER (WHERE m24_hr_median_12_24h IS NULL) AS m24_hr_missing,
--        COUNT(*) FILTER (WHERE m12_rr_last_by_12h IS NULL) AS m12_rr_missing,
--        COUNT(*) FILTER (WHERE m24_rr_last_by_24h IS NULL) AS m24_rr_missing,
--        COUNT(*) FILTER (WHERE m12_spo2_median_6_12h IS NULL) AS m12_spo2_missing,
--        COUNT(*) FILTER (WHERE m24_spo2_median_12_24h IS NULL) AS m24_spo2_missing,
--        COUNT(*) FILTER (WHERE m12_bun_last_by_12h IS NULL) AS m12_bun_missing,
--        COUNT(*) FILTER (WHERE m24_bun_last_by_24h IS NULL) AS m24_bun_missing
-- FROM pg_temp.tmp_eicu_l24_final;
-- Expected: 0, 0, 32, 26, 231, 215, 44, 38, 243, 58.
-- For a local lab mapping check, inspect aggregate labname frequencies by
-- labnameid for 100090 and 100086 before applying the query. No patient IDs.
-- SELECT labnameid, labname, COUNT(*) AS n
-- FROM eicu_crd.lab WHERE labnameid IN (100090, 100086)
-- GROUP BY labnameid, labname ORDER BY labnameid, n DESC, labname;
