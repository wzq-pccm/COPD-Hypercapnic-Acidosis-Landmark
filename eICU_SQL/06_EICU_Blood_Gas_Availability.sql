-- ============================================================================
-- 06 | eICU-CRD: Early paired blood-gas availability and index-cohort features
-- Database: eICU-CRD v2.0 | PostgreSQL
-- Study: Comparative prognostic performance of later versus earlier clinical
-- information in ICU patients with COPD and documented hypercapnic acidosis.
--
-- Provenance: original EICU-06.txt (historical S4 extraction, now S2).
-- The COPD diagnosis predicate is replaced with the direct ICD-code definition
-- used in EICU-A through EICU-E-v2. Temporary-table cleanup is scoped to pg_temp.
-- All other executable extraction rules and the original output schema remain
-- unchanged. Run the entire file in ONE session, stopping on errors.
--
-- Required source relations (schema eicu_crd): diagnosis, patient, lab,
-- vitalperiodic, nursecharting, respiratorycharting, respiratorycare,
-- medication and infusiondrug. The historical import uses local labnameid
-- (pH = 100090, PaCO2 = 100086) and medication.drugnameid mappings. No local
-- diagnosis dictionary is required. Installations without these fields require
-- verified equivalent mappings; their portability has not been established.
--
-- Cohort: select one eligible index ICU stay per patient (age convention and
-- unitvisitnumber = 1 as in module 01; smallest qualifying patientunitstayid)
-- BEFORE assessing blood-gas availability, acidosis or landmark eligibility.
-- The nonnumeric/missing age fallback of 90 is retained. The primary S2
-- grouping variable is complete_paired_bg_available, defined by at least one
-- same-offset valid pH (6.8-7.8) and PaCO2 (10-200 mmHg) pair in the inclusive
-- ICU -12 h to +6 h window. Duplicate components at an offset are aggregated
-- by MAX before range validation. Arterial origin is not independently verified.
-- The closest complete pair is selected before evaluating pH < 7.35 and
-- PaCO2 > 45; the acidosis flag is only for flow QC, not S2 group assignment.
--
-- Descriptions: median HR and SpO2, latest RR and valid GCS during 0-6 h;
-- latest BUN during -6 to +6 h; documented IMV status at +6 h; historical
-- NIV/vasopressor evidence during 0-6 h; ICU and overall hospital mortality
-- and lengths of stay. No missing-predictor exclusion or imputation. The
-- original +6 h availability indicator and NULL handling are retained; the
-- early clinical windows do not require every index stay to reach +6 h.
-- Recorded offsets and derived intervals do not establish real-time availability.
--
-- IMPORTANT: the historical niv_any_0_6h and vasopressor_any_0_6h fields
-- remain in this export for R0 QC. Final S2 treatment rows use group-level
-- documented-evidence counts from module 11 (EICU-E-v2), read once from its
-- repeated aggregate columns. All other S2 descriptions use this export.
-- Absence of recorded evidence does not establish absence of treatment.
--
-- Output: tmp_s4e_final, one row per selected index stay; 98 columns.
-- Export ALL rows from the final SELECT as EICU-06.csv or EICU-06.xlsx.
-- Map this separate upstream-cohort export to EICU_origS2 in R0. The original
-- R0 filename is retained in the R input specification until the data import
-- workflow is updated. Do not merge it as the 24-h landmark model cohort.
--
-- Study-snapshot QC targets: 9,868 index stays; 5,695 with and 4,173 without
-- a complete early pair; 2,504 with closest-pair hypercapnic acidosis.
-- Final S2 updated counts (with/without pair): NIV 1,648/584; vasopressors
-- 649/224. These are comparison targets, not hard-coded extraction filters.
-- Cross-check cohort identifiers, group membership and treatment summaries
-- against historical data and modules 09 and 11 on rerun.
--
-- Data governance: patient-level records, IDs and derived exports must remain
-- local in the credentialed environment. Publish code, not patient data.
-- ============================================================================

-- Optional settings. Uncomment only if permitted.
-- SET statement_timeout = 0;
-- SET jit = off;
-- SET work_mem = '256MB';

-- ============================================================================
-- STEP 0. Clear this module's temporary tables
-- ============================================================================
DROP TABLE IF EXISTS pg_temp.tmp_s4e_copd_stays;
DROP TABLE IF EXISTS pg_temp.tmp_s4e_basic;
DROP TABLE IF EXISTS pg_temp.tmp_s4e_bg_raw;
DROP TABLE IF EXISTS pg_temp.tmp_s4e_bg_summary;
DROP TABLE IF EXISTS pg_temp.tmp_s4e_closest_any_bg_component;
DROP TABLE IF EXISTS pg_temp.tmp_s4e_closest_paired_bg;
DROP TABLE IF EXISTS pg_temp.tmp_s4e_vital_events;
DROP TABLE IF EXISTS pg_temp.tmp_s4e_vitals;
DROP TABLE IF EXISTS pg_temp.tmp_s4e_gcs_raw;
DROP TABLE IF EXISTS pg_temp.tmp_s4e_gcs_last;
DROP TABLE IF EXISTS pg_temp.tmp_s4e_lab_events;
DROP TABLE IF EXISTS pg_temp.tmp_s4e_lab_summary;
DROP TABLE IF EXISTS pg_temp.tmp_s4e_respchart_events;
DROP TABLE IF EXISTS pg_temp.tmp_s4e_resp_state_at_offset;
DROP TABLE IF EXISTS pg_temp.tmp_s4e_latest_resp_state_6h;
DROP TABLE IF EXISTS pg_temp.tmp_s4e_respcare_intervals;
DROP TABLE IF EXISTS pg_temp.tmp_s4e_respcare_status;
DROP TABLE IF EXISTS pg_temp.tmp_s4e_airway_events;
DROP TABLE IF EXISTS pg_temp.tmp_s4e_airway_status;
DROP TABLE IF EXISTS pg_temp.tmp_s4e_imv;
DROP TABLE IF EXISTS pg_temp.tmp_s4e_niv;
DROP TABLE IF EXISTS pg_temp.tmp_s4e_vaso_med_events;
DROP TABLE IF EXISTS pg_temp.tmp_s4e_vaso_inf_events;
DROP TABLE IF EXISTS pg_temp.tmp_s4e_vasopressor;
DROP TABLE IF EXISTS pg_temp.tmp_s4e_final;

-- ============================================================================
-- STEP 1. Identify COPD-related ICU stays using direct ICD codes
-- COPD: ICD-9-CM 491.20 or ICD-10-CM J44.9.
-- AECOPD: ICD-9-CM 491.21 or ICD-10-CM J44.1.
-- Match codes at patientunitstayid level; no local diagnosis dictionary.
-- The diagnosis predicate is identical to modules 01 and 07-11.
-- ============================================================================
CREATE TEMP TABLE tmp_s4e_copd_stays
ON COMMIT PRESERVE ROWS AS
SELECT DISTINCT
    dia.patientunitstayid
FROM eicu_crd.diagnosis AS dia

WHERE COALESCE(dia.icd9code, '')
      ~* E'(^|[^0-9A-Z])(491\\.20|J44\\.9|491\\.21|J44\\.1)([^0-9A-Z]|$)';

CREATE UNIQUE INDEX tmp_s4e_copd_stays_idx
    ON tmp_s4e_copd_stays (patientunitstayid);
ANALYZE tmp_s4e_copd_stays;

-- ============================================================================
-- STEP 2. Select one qualifying index ICU stay per unique patient
--
-- This reproduces the locked study ordering:
--   - age 18-120
--   - unitvisitnumber = 1
--   - one ICU stay per uniquepid; lowest qualifying patientunitstayid
--   - selection occurs before ABG availability is assessed
-- ============================================================================
CREATE TEMP TABLE tmp_s4e_basic
ON COMMIT PRESERVE ROWS AS
SELECT DISTINCT ON (pat.uniquepid)
    pat.uniquepid,
    pat.patienthealthsystemstayid,
    pat.patientunitstayid,
    pat.hospitalid,

    CASE
        WHEN pat.age ~ '^[0-9]+$' THEN pat.age::integer
        ELSE 90
    END AS age,

    pat.gender,

    CASE
        WHEN LOWER(TRIM(COALESCE(pat.gender, ''))) = 'female' THEN 1
        WHEN LOWER(TRIM(COALESCE(pat.gender, ''))) = 'male' THEN 0
        ELSE NULL
    END::integer AS female,

    pat.ethnicity,
    pat.unittype,
    pat.unitadmitsource,
    pat.unitstaytype,
    pat.apacheadmissiondx,

    pat.unitvisitnumber,
    pat.hospitaladmitoffset,
    pat.unitdischargeoffset,
    pat.hospitaldischargeoffset,
    pat.unitdischargelocation,
    pat.hospitaldischargelocation,
    pat.unitdischargestatus,
    pat.hospitaldischargestatus,

    -- Availability at the exact +6 h assessment time.
    CASE
        WHEN pat.unitdischargeoffset IS NOT NULL
         AND pat.unitdischargeoffset > 360
         AND (
                pat.hospitaldischargeoffset IS NULL
                OR pat.hospitaldischargeoffset > 360
             )
        THEN 1
        WHEN pat.unitdischargeoffset IS NOT NULL
         AND pat.unitdischargeoffset <= 360
        THEN 0
        ELSE NULL
    END::integer AS alive_hospitalized_in_icu_at_6h,

    -- Mortality outcomes.
    CASE
        WHEN LOWER(TRIM(COALESCE(pat.unitdischargestatus, '')))
             LIKE '%expired%'
          OR LOWER(TRIM(COALESCE(pat.unitdischargestatus, '')))
             LIKE '%dead%'
          OR LOWER(TRIM(COALESCE(pat.unitdischargestatus, '')))
             LIKE '%deceased%'
        THEN 1
        ELSE 0
    END::integer AS icu_mortality,

    CASE
        WHEN LOWER(TRIM(COALESCE(pat.hospitaldischargestatus, '')))
             LIKE '%expired%'
          OR LOWER(TRIM(COALESCE(pat.hospitaldischargestatus, '')))
             LIKE '%dead%'
          OR LOWER(TRIM(COALESCE(pat.hospitaldischargestatus, '')))
             LIKE '%deceased%'
        THEN 1
        ELSE 0
    END::integer AS hospital_mortality,

    -- Lengths of stay in days.
    CASE
        WHEN pat.unitdischargeoffset IS NOT NULL
         AND pat.unitdischargeoffset >= 0
        THEN pat.unitdischargeoffset::numeric / 1440.0
        ELSE NULL
    END AS icu_los_days,

    CASE
        WHEN pat.hospitaldischargeoffset IS NOT NULL
         AND pat.hospitaladmitoffset IS NOT NULL
         AND pat.hospitaldischargeoffset >= pat.hospitaladmitoffset
        THEN (
            pat.hospitaldischargeoffset
            - pat.hospitaladmitoffset
        )::numeric / 1440.0
        ELSE NULL
    END AS hospital_los_days

FROM eicu_crd.patient AS pat
INNER JOIN tmp_s4e_copd_stays AS copd
    ON copd.patientunitstayid = pat.patientunitstayid
WHERE
    (
        CASE
            WHEN pat.age ~ '^[0-9]+$' THEN pat.age::integer
            ELSE 90
        END
    ) BETWEEN 18 AND 120
  AND pat.unitvisitnumber = 1
ORDER BY
    pat.uniquepid,
    pat.unitvisitnumber,
    pat.patientunitstayid;

CREATE UNIQUE INDEX tmp_s4e_basic_unitstay_idx
    ON tmp_s4e_basic (patientunitstayid);
CREATE INDEX tmp_s4e_basic_healthstay_idx
    ON tmp_s4e_basic (patienthealthsystemstayid);
CREATE INDEX tmp_s4e_basic_uniquepid_idx
    ON tmp_s4e_basic (uniquepid);
ANALYZE tmp_s4e_basic;

-- ============================================================================
-- STEP 3. pH and PaCO2 records in ICU -12 h to +6 h
--
-- All candidate pH and PaCO2 records are assembled by laboratory offset.
-- A complete paired blood gas requires valid pH and PaCO2 at the same offset.
-- ============================================================================
CREATE TEMP TABLE tmp_s4e_bg_raw
ON COMMIT PRESERVE ROWS AS
SELECT
    b.uniquepid,
    b.patienthealthsystemstayid,
    b.patientunitstayid,
    lab.labresultoffset AS offset_min,

    MAX(
        CASE
            WHEN lab.labnameid = 100090 THEN lab.labresult
            ELSE NULL
        END
    ) AS ph_raw,

    MAX(
        CASE
            WHEN lab.labnameid = 100086 THEN lab.labresult
            ELSE NULL
        END
    ) AS paco2_raw,

    CASE
        WHEN MAX(
            CASE
                WHEN lab.labnameid = 100090 THEN lab.labresult
                ELSE NULL
            END
        ) BETWEEN 6.8 AND 7.8
        THEN MAX(
            CASE
                WHEN lab.labnameid = 100090 THEN lab.labresult
                ELSE NULL
            END
        )
        ELSE NULL
    END AS ph,

    CASE
        WHEN MAX(
            CASE
                WHEN lab.labnameid = 100086 THEN lab.labresult
                ELSE NULL
            END
        ) BETWEEN 10 AND 200
        THEN MAX(
            CASE
                WHEN lab.labnameid = 100086 THEN lab.labresult
                ELSE NULL
            END
        )
        ELSE NULL
    END AS paco2

FROM tmp_s4e_basic AS b
INNER JOIN eicu_crd.lab AS lab
    ON lab.patientunitstayid = b.patientunitstayid
   AND lab.labresultoffset BETWEEN -720 AND 360
   AND lab.labnameid IN (100090, 100086)
WHERE lab.labresult IS NOT NULL
GROUP BY
    b.uniquepid,
    b.patienthealthsystemstayid,
    b.patientunitstayid,
    lab.labresultoffset;

CREATE INDEX tmp_s4e_bg_raw_stay_time_idx
    ON tmp_s4e_bg_raw (patientunitstayid, offset_min);
ANALYZE tmp_s4e_bg_raw;

-- ============================================================================
-- STEP 4. Blood-gas availability summary for all selected ICU admissions
--
-- any_early_bg_component_available:
--   At least one raw pH OR PaCO2 result is recorded in the window.
--
-- any_valid_early_bg_component_available:
--   At least one physiologically valid pH OR PaCO2 value is present.
--
-- complete_paired_bg_available:
--   At least one same-offset valid pH AND PaCO2 pair is present.
--   This is the PRIMARY Supplementary Table S2 grouping variable.
-- ============================================================================
CREATE TEMP TABLE tmp_s4e_bg_summary
ON COMMIT PRESERVE ROWS AS
SELECT
    b.uniquepid,
    b.patienthealthsystemstayid,
    b.patientunitstayid,

    -- All assembled pH/PaCO2 offsets in ICU -12 h to +6 h.
    COUNT(r.offset_min)::integer AS early_bg_offset_n,

    -- Raw component-level availability counts before range validation.
    COUNT(*) FILTER (
        WHERE r.ph_raw IS NOT NULL
    )::integer AS early_bg_raw_ph_offset_n,

    COUNT(*) FILTER (
        WHERE r.paco2_raw IS NOT NULL
    )::integer AS early_bg_raw_paco2_offset_n,

    COUNT(*) FILTER (
        WHERE r.ph_raw IS NOT NULL
           OR r.paco2_raw IS NOT NULL
    )::integer AS early_bg_raw_component_offset_n,

    -- Valid component-level availability counts after range validation.
    COUNT(*) FILTER (
        WHERE r.ph IS NOT NULL
    )::integer AS early_bg_valid_ph_offset_n,

    COUNT(*) FILTER (
        WHERE r.paco2 IS NOT NULL
    )::integer AS early_bg_valid_paco2_offset_n,

    COUNT(*) FILTER (
        WHERE r.ph IS NOT NULL
           OR r.paco2 IS NOT NULL
    )::integer AS early_bg_valid_component_offset_n,

    -- Same-offset complete pair and incomplete valid-component patterns.
    COUNT(*) FILTER (
        WHERE r.ph IS NOT NULL
          AND r.paco2 IS NOT NULL
    )::integer AS complete_paired_bg_n,

    COUNT(*) FILTER (
        WHERE r.ph IS NOT NULL
          AND r.paco2 IS NULL
    )::integer AS valid_ph_only_bg_offset_n,

    COUNT(*) FILTER (
        WHERE r.ph IS NULL
          AND r.paco2 IS NOT NULL
    )::integer AS valid_paco2_only_bg_offset_n,

    COUNT(*) FILTER (
        WHERE r.offset_min IS NOT NULL
          AND (r.ph_raw IS NOT NULL OR r.paco2_raw IS NOT NULL)
          AND r.ph IS NULL
          AND r.paco2 IS NULL
    )::integer AS raw_component_but_no_valid_component_offset_n,

    CASE
        WHEN COUNT(*) FILTER (
            WHERE r.ph_raw IS NOT NULL
               OR r.paco2_raw IS NOT NULL
        ) > 0
        THEN 1
        ELSE 0
    END::integer AS any_early_bg_component_available,

    CASE
        WHEN COUNT(*) FILTER (
            WHERE r.ph IS NOT NULL
               OR r.paco2 IS NOT NULL
        ) > 0
        THEN 1
        ELSE 0
    END::integer AS any_valid_early_bg_component_available,

    CASE
        WHEN COUNT(*) FILTER (
            WHERE r.ph IS NOT NULL
              AND r.paco2 IS NOT NULL
        ) > 0
        THEN 1
        ELSE 0
    END::integer AS complete_paired_bg_available

FROM tmp_s4e_basic AS b
LEFT JOIN tmp_s4e_bg_raw AS r
    ON r.patientunitstayid = b.patientunitstayid
GROUP BY
    b.uniquepid,
    b.patienthealthsystemstayid,
    b.patientunitstayid;

CREATE UNIQUE INDEX tmp_s4e_bg_summary_stay_idx
    ON tmp_s4e_bg_summary (patientunitstayid);
ANALYZE tmp_s4e_bg_summary;

-- ============================================================================
-- STEP 5A. Closest offset containing either raw pH or raw PaCO2
--
--     This offset is retained for timing and incomplete-pattern QC even when
--     no same-offset complete valid pH/PaCO2 pair exists. Raw and range-
--     validated values are both exported so invalid-only records are auditable.
-- ============================================================================
CREATE TEMP TABLE tmp_s4e_closest_any_bg_component
ON COMMIT PRESERVE ROWS AS
SELECT
    x.uniquepid,
    x.patienthealthsystemstayid,
    x.patientunitstayid,
    x.offset_min AS closest_any_bg_component_offset_min,
    x.ph_raw AS closest_any_bg_ph_raw,
    x.paco2_raw AS closest_any_bg_paco2_raw,
    x.ph AS closest_any_bg_ph,
    x.paco2 AS closest_any_bg_paco2,

    CASE
        WHEN x.offset_min < 0 THEN 'pre_icu'
        WHEN x.offset_min = 0 THEN 'at_icu'
        ELSE 'post_icu'
    END AS closest_any_bg_position,

    CASE
        WHEN x.ph IS NOT NULL AND x.paco2 IS NOT NULL
            THEN 'complete_valid_pair'
        WHEN x.ph IS NOT NULL AND x.paco2 IS NULL
            THEN 'valid_ph_only'
        WHEN x.ph IS NULL AND x.paco2 IS NOT NULL
            THEN 'valid_paco2_only'
        WHEN (x.ph_raw IS NOT NULL OR x.paco2_raw IS NOT NULL)
         AND x.ph IS NULL AND x.paco2 IS NULL
            THEN 'raw_component_present_but_no_valid_component'
        ELSE 'other'
    END AS closest_any_bg_component_pattern

FROM (
    SELECT
        r.*,
        ROW_NUMBER() OVER (
            PARTITION BY r.patientunitstayid
            ORDER BY
                ABS(r.offset_min) ASC,
                r.offset_min ASC
        ) AS rn
    FROM tmp_s4e_bg_raw AS r
    WHERE r.ph_raw IS NOT NULL
       OR r.paco2_raw IS NOT NULL
) AS x
WHERE x.rn = 1;

CREATE UNIQUE INDEX tmp_s4e_closest_any_bg_component_stay_idx
    ON tmp_s4e_closest_any_bg_component (patientunitstayid);
ANALYZE tmp_s4e_closest_any_bg_component;

-- ============================================================================
-- STEP 5B. Closest complete valid paired pH/PaCO2 for flowchart and cohort QC
--
--     Select the closest complete valid pair first, then classify hypercapnic
--     acidosis. Thresholds do not define the S2 availability groups.
-- ============================================================================
CREATE TEMP TABLE tmp_s4e_closest_paired_bg
ON COMMIT PRESERVE ROWS AS
SELECT
    x.uniquepid,
    x.patienthealthsystemstayid,
    x.patientunitstayid,
    x.offset_min AS closest_paired_bg_offset_min,
    x.ph AS closest_paired_ph,
    x.paco2 AS closest_paired_paco2,

    CASE
        WHEN x.offset_min < 0 THEN 'pre_icu'
        WHEN x.offset_min = 0 THEN 'at_icu'
        ELSE 'post_icu'
    END AS closest_paired_bg_position,

    CASE
        WHEN x.ph < 7.35
         AND x.paco2 > 45
        THEN 1
        ELSE 0
    END::integer AS closest_paired_bg_hypercapnic_acidosis

FROM (
    SELECT
        r.*,
        ROW_NUMBER() OVER (
            PARTITION BY r.patientunitstayid
            ORDER BY
                ABS(r.offset_min) ASC,
                r.offset_min ASC
        ) AS rn
    FROM tmp_s4e_bg_raw AS r
    WHERE r.ph IS NOT NULL
      AND r.paco2 IS NOT NULL
) AS x
WHERE x.rn = 1;

CREATE UNIQUE INDEX tmp_s4e_closest_paired_bg_stay_idx
    ON tmp_s4e_closest_paired_bg (patientunitstayid);
ANALYZE tmp_s4e_closest_paired_bg;

-- ============================================================================
-- STEP 6. Early vital signs during ICU 0-6 h
-- ============================================================================
CREATE TEMP TABLE tmp_s4e_vital_events
ON COMMIT PRESERVE ROWS AS
SELECT
    b.patientunitstayid,
    vp.observationoffset AS offset_min,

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

FROM tmp_s4e_basic AS b
INNER JOIN eicu_crd.vitalperiodic AS vp
    ON vp.patientunitstayid = b.patientunitstayid
   AND vp.observationoffset BETWEEN 0 AND 360
WHERE vp.heartrate IS NOT NULL
   OR vp.respiration IS NOT NULL
   OR vp.sao2 IS NOT NULL;

CREATE INDEX tmp_s4e_vital_events_stay_time_idx
    ON tmp_s4e_vital_events (patientunitstayid, offset_min);
ANALYZE tmp_s4e_vital_events;

CREATE TEMP TABLE tmp_s4e_vitals
ON COMMIT PRESERVE ROWS AS
WITH vital_summary AS (
    SELECT
        patientunitstayid,

        PERCENTILE_CONT(0.5) WITHIN GROUP (
            ORDER BY heart_rate
        ) FILTER (
            WHERE heart_rate IS NOT NULL
        ) AS hr_median_0_6h,

        COUNT(heart_rate) FILTER (
            WHERE heart_rate IS NOT NULL
        )::integer AS hr_n_0_6h,

        PERCENTILE_CONT(0.5) WITHIN GROUP (
            ORDER BY spo2
        ) FILTER (
            WHERE spo2 IS NOT NULL
        ) AS spo2_median_0_6h,

        COUNT(spo2) FILTER (
            WHERE spo2 IS NOT NULL
        )::integer AS spo2_n_0_6h,

        COUNT(resp_rate) FILTER (
            WHERE resp_rate IS NOT NULL
        )::integer AS rr_n_0_6h
    FROM tmp_s4e_vital_events
    GROUP BY patientunitstayid
),
last_rr AS (
    SELECT DISTINCT ON (patientunitstayid)
        patientunitstayid,
        resp_rate AS rr_last_0_6h,
        offset_min AS rr_last_offset_0_6h
    FROM tmp_s4e_vital_events
    WHERE resp_rate IS NOT NULL
    ORDER BY
        patientunitstayid,
        offset_min DESC,
        resp_rate DESC
)
SELECT
    b.patientunitstayid,
    s.hr_median_0_6h,
    rr.rr_last_0_6h,
    s.spo2_median_0_6h,
    COALESCE(s.hr_n_0_6h, 0)::integer AS hr_n_0_6h,
    COALESCE(s.rr_n_0_6h, 0)::integer AS rr_n_0_6h,
    COALESCE(s.spo2_n_0_6h, 0)::integer AS spo2_n_0_6h,
    rr.rr_last_offset_0_6h
FROM tmp_s4e_basic AS b
LEFT JOIN vital_summary AS s
    ON s.patientunitstayid = b.patientunitstayid
LEFT JOIN last_rr AS rr
    ON rr.patientunitstayid = b.patientunitstayid;

CREATE UNIQUE INDEX tmp_s4e_vitals_stay_idx
    ON tmp_s4e_vitals (patientunitstayid);
ANALYZE tmp_s4e_vitals;

-- ============================================================================
-- STEP 7. GCS during ICU 0-6 h
--
-- Hierarchy:
--   1) Prefer explicitly recorded total GCS.
--   2) Otherwise reconstruct a total from complete same-offset Eye + Verbal
--      + Motor components.
--
-- Select the latest valid score within 0-6 h; no default for intubation
-- or sedation. The recorded assessment offset, rather than a verified
-- pre-cutoff entry time, determines eligibility.
-- ============================================================================
CREATE TEMP TABLE tmp_s4e_gcs_raw
ON COMMIT PRESERVE ROWS AS
SELECT
    b.patientunitstayid,
    nc.nursingchartoffset AS offset_min,
    nc.nursingchartentryoffset AS entry_offset_min,
    nc.nursingchartid,

    LOWER(TRIM(COALESCE(
        nc.nursingchartcelltypevallabel, ''
    ))) AS label,

    LOWER(TRIM(COALESCE(
        nc.nursingchartcelltypevalname, ''
    ))) AS name,

    TRIM(COALESCE(
        nc.nursingchartvalue, ''
    )) AS raw_value,

    CASE
        WHEN TRIM(COALESCE(
            nc.nursingchartvalue, ''
        )) ~ '^[0-9]+([.][0-9]+)?$'
        THEN TRIM(nc.nursingchartvalue)::numeric
        ELSE NULL
    END AS numeric_value

FROM tmp_s4e_basic AS b
INNER JOIN eicu_crd.nursecharting AS nc
    ON nc.patientunitstayid = b.patientunitstayid
   AND nc.nursingchartoffset BETWEEN 0 AND 360
WHERE
       LOWER(TRIM(COALESCE(
           nc.nursingchartcelltypevallabel, ''
       ))) LIKE '%glasgow%'
    OR LOWER(TRIM(COALESCE(
           nc.nursingchartcelltypevalname, ''
       ))) LIKE '%glasgow%'
    OR LOWER(TRIM(COALESCE(
           nc.nursingchartcelltypevalname, ''
       ))) LIKE '%gcs%';

CREATE INDEX tmp_s4e_gcs_raw_stay_time_idx
    ON tmp_s4e_gcs_raw (patientunitstayid, offset_min);
ANALYZE tmp_s4e_gcs_raw;

CREATE TEMP TABLE tmp_s4e_gcs_last
ON COMMIT PRESERVE ROWS AS
WITH recorded_total_ranked AS (
    SELECT
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,
        numeric_value::integer AS gcs_total,
        ROW_NUMBER() OVER (
            PARTITION BY patientunitstayid, offset_min
            ORDER BY
                entry_offset_min DESC NULLS LAST,
                nursingchartid DESC NULLS LAST
        ) AS rn
    FROM tmp_s4e_gcs_raw
    WHERE numeric_value BETWEEN 3 AND 15
      AND (
            (
                label = 'glasgow coma score'
                AND name = 'gcs total'
            )
            OR
            (
                label = 'score (glasgow coma scale)'
                AND name = 'value'
            )
          )
),
recorded_total AS (
    SELECT
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,
        gcs_total
    FROM recorded_total_ranked
    WHERE rn = 1
),
component_candidates AS (
    SELECT
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,
        CASE
            WHEN (
                   name IN (
                       'eyes', 'eye', 'eye opening',
                       'gcs eye', 'gcs eyes'
                   )
                OR name LIKE '%eye opening%'
                OR name LIKE '%gcs eye%'
                OR label LIKE '%eye opening%'
                OR label LIKE '%gcs eye%'
            )
             AND numeric_value BETWEEN 1 AND 4
            THEN 'eye'

            WHEN (
                   name IN (
                       'verbal', 'verbal response', 'gcs verbal'
                   )
                OR name LIKE '%verbal%'
                OR label LIKE '%verbal%'
            )
             AND numeric_value BETWEEN 1 AND 5
            THEN 'verbal'

            WHEN (
                   name IN (
                       'motor', 'motor response', 'gcs motor'
                   )
                OR name LIKE '%motor%'
                OR label LIKE '%motor%'
            )
             AND numeric_value BETWEEN 1 AND 6
            THEN 'motor'
            ELSE NULL
        END AS component_name,
        numeric_value::integer AS component_value
    FROM tmp_s4e_gcs_raw
    WHERE numeric_value IS NOT NULL
),
component_ranked AS (
    SELECT
        *,
        ROW_NUMBER() OVER (
            PARTITION BY
                patientunitstayid,
                offset_min,
                component_name
            ORDER BY
                entry_offset_min DESC NULLS LAST,
                nursingchartid DESC NULLS LAST
        ) AS rn
    FROM component_candidates
    WHERE component_name IS NOT NULL
),
component_latest AS (
    SELECT
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,
        component_name,
        component_value
    FROM component_ranked
    WHERE rn = 1
),
components_at_offset AS (
    SELECT
        patientunitstayid,
        offset_min,
        MAX(entry_offset_min) AS entry_offset_min,
        MAX(nursingchartid) AS nursingchartid,
        MAX(CASE WHEN component_name = 'eye'
                 THEN component_value END) AS gcs_eye,
        MAX(CASE WHEN component_name = 'verbal'
                 THEN component_value END) AS gcs_verbal,
        MAX(CASE WHEN component_name = 'motor'
                 THEN component_value END) AS gcs_motor
    FROM component_latest
    GROUP BY patientunitstayid, offset_min
),
component_total AS (
    SELECT
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,
        gcs_eye,
        gcs_verbal,
        gcs_motor,
        (gcs_eye + gcs_verbal + gcs_motor)::integer AS gcs_total
    FROM components_at_offset
    WHERE gcs_eye IS NOT NULL
      AND gcs_verbal IS NOT NULL
      AND gcs_motor IS NOT NULL
      AND (gcs_eye + gcs_verbal + gcs_motor) BETWEEN 3 AND 15
),
total_candidates AS (
    SELECT
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,
        gcs_total,
        NULL::integer AS gcs_eye,
        NULL::integer AS gcs_verbal,
        NULL::integer AS gcs_motor,
        1::integer AS source_priority,
        'recorded_total'::text AS gcs_source
    FROM recorded_total

    UNION ALL

    SELECT
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,
        gcs_total,
        gcs_eye,
        gcs_verbal,
        gcs_motor,
        2::integer AS source_priority,
        'component_sum'::text AS gcs_source
    FROM component_total
),
gcs_at_offset AS (
    SELECT DISTINCT ON (patientunitstayid, offset_min)
        *
    FROM total_candidates
    ORDER BY
        patientunitstayid,
        offset_min,
        source_priority ASC,
        entry_offset_min DESC NULLS LAST,
        nursingchartid DESC NULLS LAST
)
SELECT DISTINCT ON (patientunitstayid)
    patientunitstayid,
    gcs_total::integer AS gcs_last_0_6h,
    offset_min AS gcs_last_offset_0_6h,
    gcs_source,
    gcs_eye,
    gcs_verbal,
    gcs_motor
FROM gcs_at_offset
WHERE offset_min BETWEEN 0 AND 360
ORDER BY
    patientunitstayid,
    offset_min DESC,
    entry_offset_min DESC NULLS LAST,
    nursingchartid DESC NULLS LAST,
    source_priority ASC;

CREATE UNIQUE INDEX tmp_s4e_gcs_last_stay_idx
    ON tmp_s4e_gcs_last (patientunitstayid);
ANALYZE tmp_s4e_gcs_last;

-- ============================================================================
-- STEP 8. Early BUN, hemoglobin and WBC
--
-- Window:
--   ICU -6 h through ICU +6 h, offsets -360 through 360.
-- Selection:
--   Last valid value by +6 h.
-- ============================================================================
CREATE TEMP TABLE tmp_s4e_lab_events
ON COMMIT PRESERVE ROWS AS
WITH classified_lab AS (
    SELECT
        b.patientunitstayid,
        lab.labresultoffset AS offset_min,

        CASE
            WHEN
                LOWER(TRIM(COALESCE(lab.labname, '')))
                IN ('bun', 'blood urea nitrogen')
                OR LOWER(TRIM(COALESCE(lab.labname, '')))
                   LIKE '%blood urea nitrogen%'
            THEN 'bun'

            WHEN (
                   LOWER(TRIM(COALESCE(lab.labname, '')))
                   IN ('hgb', 'hemoglobin')
                OR LOWER(TRIM(COALESCE(lab.labname, '')))
                   LIKE 'hgb%'
                OR LOWER(TRIM(COALESCE(lab.labname, '')))
                   LIKE '%hemoglobin%'
            )
             AND LOWER(TRIM(COALESCE(lab.labname, '')))
                 NOT LIKE '%carboxyhemoglobin%'
             AND LOWER(TRIM(COALESCE(lab.labname, '')))
                 NOT LIKE '%methemoglobin%'
             AND LOWER(TRIM(COALESCE(lab.labname, '')))
                 NOT LIKE '%oxyhemoglobin%'
            THEN 'hemoglobin'

            WHEN
                LOWER(TRIM(COALESCE(lab.labname, '')))
                IN ('wbc', 'wbc count', 'white blood cell count')
                OR LOWER(TRIM(COALESCE(lab.labname, '')))
                   LIKE 'wbc%'
                OR LOWER(TRIM(COALESCE(lab.labname, '')))
                   LIKE '%white blood cell%'
            THEN 'wbc'
            ELSE NULL
        END AS feature,

        lab.labresult AS raw_value

    FROM tmp_s4e_basic AS b
    INNER JOIN eicu_crd.lab AS lab
        ON lab.patientunitstayid = b.patientunitstayid
       AND lab.labresultoffset BETWEEN -360 AND 360
    WHERE lab.labresult IS NOT NULL
)
SELECT
    patientunitstayid,
    offset_min,
    feature,
    CASE
        WHEN feature = 'bun'
         AND raw_value BETWEEN 1 AND 300
        THEN raw_value
        WHEN feature = 'hemoglobin'
         AND raw_value BETWEEN 3 AND 25
        THEN raw_value
        WHEN feature = 'wbc'
         AND raw_value BETWEEN 0.1 AND 200
        THEN raw_value
        ELSE NULL
    END AS value
FROM classified_lab
WHERE feature IS NOT NULL;

CREATE INDEX tmp_s4e_lab_events_stay_feature_time_idx
    ON tmp_s4e_lab_events (
        patientunitstayid, feature, offset_min
    );
ANALYZE tmp_s4e_lab_events;

CREATE TEMP TABLE tmp_s4e_lab_summary
ON COMMIT PRESERVE ROWS AS
WITH valid_labs AS (
    SELECT *
    FROM tmp_s4e_lab_events
    WHERE value IS NOT NULL
),
counts AS (
    SELECT
        patientunitstayid,
        COUNT(*) FILTER (
            WHERE feature = 'bun'
        )::integer AS bun_n_m6_to_p6h,
        COUNT(*) FILTER (
            WHERE feature = 'hemoglobin'
        )::integer AS hemoglobin_n_m6_to_p6h,
        COUNT(*) FILTER (
            WHERE feature = 'wbc'
        )::integer AS wbc_n_m6_to_p6h
    FROM valid_labs
    GROUP BY patientunitstayid
),
last_bun AS (
    SELECT DISTINCT ON (patientunitstayid)
        patientunitstayid,
        value AS bun_last_m6_to_p6h,
        offset_min AS bun_last_offset_m6_to_p6h
    FROM valid_labs
    WHERE feature = 'bun'
    ORDER BY patientunitstayid, offset_min DESC, value DESC
),
last_hb AS (
    SELECT DISTINCT ON (patientunitstayid)
        patientunitstayid,
        value AS hemoglobin_last_m6_to_p6h,
        offset_min AS hemoglobin_last_offset_m6_to_p6h
    FROM valid_labs
    WHERE feature = 'hemoglobin'
    ORDER BY patientunitstayid, offset_min DESC, value DESC
),
last_wbc AS (
    SELECT DISTINCT ON (patientunitstayid)
        patientunitstayid,
        value AS wbc_last_m6_to_p6h,
        offset_min AS wbc_last_offset_m6_to_p6h
    FROM valid_labs
    WHERE feature = 'wbc'
    ORDER BY patientunitstayid, offset_min DESC, value DESC
)
SELECT
    b.patientunitstayid,
    bun.bun_last_m6_to_p6h,
    hb.hemoglobin_last_m6_to_p6h,
    wbc.wbc_last_m6_to_p6h,
    bun.bun_last_offset_m6_to_p6h,
    hb.hemoglobin_last_offset_m6_to_p6h,
    wbc.wbc_last_offset_m6_to_p6h,
    COALESCE(c.bun_n_m6_to_p6h, 0)::integer
        AS bun_n_m6_to_p6h,
    COALESCE(c.hemoglobin_n_m6_to_p6h, 0)::integer
        AS hemoglobin_n_m6_to_p6h,
    COALESCE(c.wbc_n_m6_to_p6h, 0)::integer
        AS wbc_n_m6_to_p6h
FROM tmp_s4e_basic AS b
LEFT JOIN last_bun AS bun
    ON bun.patientunitstayid = b.patientunitstayid
LEFT JOIN last_hb AS hb
    ON hb.patientunitstayid = b.patientunitstayid
LEFT JOIN last_wbc AS wbc
    ON wbc.patientunitstayid = b.patientunitstayid
LEFT JOIN counts AS c
    ON c.patientunitstayid = b.patientunitstayid;

CREATE UNIQUE INDEX tmp_s4e_lab_summary_stay_idx
    ON tmp_s4e_lab_summary (patientunitstayid);
ANALYZE tmp_s4e_lab_summary;

-- ============================================================================
-- STEP 9. Respiratory-charting events during ICU 0-6 h
-- ============================================================================
CREATE TEMP TABLE tmp_s4e_respchart_events
ON COMMIT PRESERVE ROWS AS
SELECT
    rc.patientunitstayid,
    COALESCE(
        rc.respchartoffset,
        rc.respchartentryoffset
    )::integer AS offset_min,

    LOWER(TRIM(COALESCE(
        rc.respchartvaluelabel, ''
    ))) AS label,

    LOWER(TRIM(COALESCE(
        rc.respchartvalue, ''
    ))) AS value

FROM eicu_crd.respiratorycharting AS rc
INNER JOIN tmp_s4e_basic AS b
    ON b.patientunitstayid = rc.patientunitstayid
WHERE COALESCE(
          rc.respchartoffset,
          rc.respchartentryoffset
      ) BETWEEN 0 AND 360;

CREATE INDEX tmp_s4e_respchart_events_stay_time_idx
    ON tmp_s4e_respchart_events (patientunitstayid, offset_min);
ANALYZE tmp_s4e_respchart_events;

-- ============================================================================
-- STEP 10. Explicit support-state classification
-- ============================================================================
CREATE TEMP TABLE tmp_s4e_resp_state_at_offset
ON COMMIT PRESERVE ROWS AS
WITH classified AS (
    SELECT
        patientunitstayid,
        offset_min,
        label,
        value,

        CASE
            WHEN
                value NOT IN (
                    '', 'off', 'none', 'no', 'stopped', 'stop',
                    'discontinued', 'not in use'
                )
                AND value NOT LIKE '%turned off%'
                AND value NOT LIKE '%not using%'
                AND value NOT LIKE '%discontinue%'
                AND value NOT LIKE '%extubat%'
                AND value NOT LIKE '%non-invasive%'
                AND value NOT LIKE '%non invasive%'
                AND value NOT LIKE '%bipap%'
                AND value NOT LIKE '%bi-pap%'
                AND value NOT LIKE '%avaps%'
                AND (
                    (
                        label IN ('o2 device', 'oxygen delivery method')
                        AND value IN ('ventilator', 'mechanical ventilator')
                    )
                    OR (
                        label LIKE '%oxygen delivery%'
                        AND value LIKE '%mechanical ventilator%'
                    )
                    OR (
                        label LIKE '%o2 device%'
                        AND value = 'ventilator'
                    )
                    OR label LIKE '%mechanical ventilator mode%'
                    OR (
                        label LIKE '%vent on/off%'
                        AND value IN (
                            'start', 'started', 'continued',
                            'continue', 'on'
                        )
                    )
                    OR label LIKE '%adult con pt/vent%'
                    OR (
                        label LIKE '%ventilator support mode%'
                        AND (
                               value LIKE '%assist control%'
                            OR value LIKE '%assist-control%'
                            OR value LIKE '%volume control%'
                            OR value LIKE '%pressure control%'
                            OR value LIKE '%controlled mechanical%'
                            OR value LIKE '%prvc%'
                            OR value LIKE '%simv%'
                            OR value LIKE '%cmv%'
                            OR value ~
                               '(^|[^a-z])(a/c|ac|vc|pc)([^a-z]|$)'
                        )
                    )
                )
            THEN 1
            ELSE 0
        END::integer AS is_active_imv,

        CASE
            WHEN
                value NOT IN (
                    '', 'off', 'none', 'no', 'stopped', 'stop',
                    'discontinued', 'not in use', 'room air'
                )
                AND value NOT LIKE '%turned off%'
                AND value NOT LIKE '%not using%'
                AND value NOT LIKE '%discontinue%'
                AND (
                       label IN (
                           'non-invasive ventilation mode',
                           'non invasive ventilation mode',
                           'bipap delivery mode'
                       )
                    OR label LIKE '%non-invasive%'
                    OR label LIKE '%non invasive%'
                    OR label LIKE '%bipap%'
                    OR label LIKE '%bi-pap%'
                    OR value LIKE '%non-invasive%'
                    OR value LIKE '%non invasive%'
                    OR value LIKE '%bipap%'
                    OR value LIKE '%bi-pap%'
                    OR value LIKE '%avaps%'
                    OR value LIKE '%facial bipap mask%'
                    OR value LIKE '%nasal bipap mask%'
                    OR (
                        label IN (
                            'o2 device',
                            'oxygen delivery method',
                            'oxygen delivery device'
                        )
                        AND value ~ '(^|[^a-z])cpap([^a-z]|$)'
                    )
                )
            THEN 1
            ELSE 0
        END::integer AS is_active_niv,

        CASE
            WHEN
                   value IN (
                       'off', 'none', 'no', 'stopped', 'stop',
                       'discontinued', 'not in use', 'room air'
                   )
                OR value LIKE '%turned off%'
                OR value LIKE '%not using%'
                OR value LIKE '%discontinue%'
                OR value LIKE '%extubat%'
                OR (
                    (
                        label IN (
                            'o2 device',
                            'oxygen delivery method',
                            'oxygen delivery device'
                        )
                        OR label LIKE '%o2 device%'
                        OR label LIKE '%oxygen delivery%'
                    )
                    AND (
                           value LIKE '%room air%'
                        OR value LIKE '%nasal cannula%'
                        OR value LIKE '%high flow nasal%'
                        OR value LIKE '%hfnc%'
                        OR value LIKE '%non-rebreather%'
                        OR value LIKE '%nonrebreather%'
                        OR value LIKE '%simple mask%'
                        OR value LIKE '%face mask%'
                        OR value LIKE '%aerosol mask%'
                        OR value LIKE '%venturi%'
                        OR value LIKE '%trach collar%'
                        OR value LIKE '%tracheostomy collar%'
                        OR value LIKE '%t-piece%'
                        OR value LIKE '%t piece%'
                    )
                )
            THEN 1
            ELSE 0
        END::integer AS is_explicit_not_imv

    FROM tmp_s4e_respchart_events
)
SELECT
    patientunitstayid,
    offset_min,
    MAX(is_active_imv)::integer AS has_imv_evidence,
    MAX(is_active_niv)::integer AS has_niv_evidence,
    MAX(is_explicit_not_imv)::integer AS has_not_imv_evidence,
    CASE
        WHEN MAX(is_active_imv) = 1 THEN 'IMV'
        WHEN MAX(is_active_niv) = 1 THEN 'NIV'
        WHEN MAX(is_explicit_not_imv) = 1 THEN 'NOT_IMV'
        ELSE NULL
    END AS support_state
FROM classified
GROUP BY
    patientunitstayid,
    offset_min
HAVING
       MAX(is_active_imv) = 1
    OR MAX(is_active_niv) = 1
    OR MAX(is_explicit_not_imv) = 1;

CREATE INDEX tmp_s4e_resp_state_stay_time_idx
    ON tmp_s4e_resp_state_at_offset (
        patientunitstayid, offset_min
    );
ANALYZE tmp_s4e_resp_state_at_offset;

CREATE TEMP TABLE tmp_s4e_latest_resp_state_6h
ON COMMIT PRESERVE ROWS AS
SELECT DISTINCT ON (r.patientunitstayid)
    r.patientunitstayid,
    r.offset_min AS evidence_offset_min,
    r.support_state,
    r.has_imv_evidence,
    r.has_niv_evidence,
    r.has_not_imv_evidence,
    CASE
        WHEN r.has_imv_evidence = 1
         AND r.has_niv_evidence = 1
        THEN 1 ELSE 0
    END::integer AS imv_niv_same_offset_overlap_qc
FROM tmp_s4e_resp_state_at_offset AS r
WHERE r.offset_min BETWEEN 120 AND 360
ORDER BY
    r.patientunitstayid,
    r.offset_min DESC;

CREATE UNIQUE INDEX tmp_s4e_latest_resp_state_stay_idx
    ON tmp_s4e_latest_resp_state_6h (patientunitstayid);
ANALYZE tmp_s4e_latest_resp_state_6h;

-- ============================================================================
-- STEP 11. respiratoryCare intervals and exact +6 h status evidence
-- ============================================================================
CREATE TEMP TABLE tmp_s4e_respcare_intervals
ON COMMIT PRESERVE ROWS AS
SELECT
    rc.patientunitstayid,
    rc.ventstartoffset::integer AS start_offset_min,
    NULLIF(rc.ventendoffset, 0)::integer AS end_offset_min,
    'current_vent_interval'::text AS interval_source
FROM eicu_crd.respiratorycare AS rc
INNER JOIN tmp_s4e_basic AS b
    ON b.patientunitstayid = rc.patientunitstayid
WHERE rc.ventstartoffset IS NOT NULL

UNION ALL

SELECT
    rc.patientunitstayid,
    rc.priorventstartoffset::integer AS start_offset_min,
    NULLIF(rc.priorventendoffset, 0)::integer AS end_offset_min,
    'prior_vent_interval'::text AS interval_source
FROM eicu_crd.respiratorycare AS rc
INNER JOIN tmp_s4e_basic AS b
    ON b.patientunitstayid = rc.patientunitstayid
WHERE rc.priorventstartoffset IS NOT NULL;

CREATE INDEX tmp_s4e_respcare_intervals_stay_time_idx
    ON tmp_s4e_respcare_intervals (
        patientunitstayid, start_offset_min, end_offset_min
    );
ANALYZE tmp_s4e_respcare_intervals;

CREATE TEMP TABLE tmp_s4e_respcare_status
ON COMMIT PRESERVE ROWS AS
SELECT
    b.patientunitstayid,

    MAX(
        CASE
            WHEN i.start_offset_min <= 360
             AND i.end_offset_min IS NOT NULL
             AND i.end_offset_min > 360
            THEN 1
            WHEN i.start_offset_min BETWEEN 120 AND 360
             AND i.end_offset_min IS NULL
            THEN 1
            ELSE 0
        END
    )::integer AS interval_supports_imv_6h,

    MAX(
        CASE
            WHEN i.start_offset_min <= 360
             AND (
                    i.end_offset_min IS NULL
                    OR i.end_offset_min > 0
                 )
            THEN 1
            ELSE 0
        END
    )::integer AS interval_any_imv_0_6h_qc

FROM tmp_s4e_basic AS b
LEFT JOIN tmp_s4e_respcare_intervals AS i
    ON i.patientunitstayid = b.patientunitstayid
   AND (
        i.end_offset_min IS NULL
        OR i.end_offset_min >= i.start_offset_min
   )
   AND i.start_offset_min <= 360
GROUP BY b.patientunitstayid;

CREATE UNIQUE INDEX tmp_s4e_respcare_status_stay_idx
    ON tmp_s4e_respcare_status (patientunitstayid);
ANALYZE tmp_s4e_respcare_status;

-- ============================================================================
-- STEP 12. Recent invasive-airway evidence
-- ============================================================================
CREATE TEMP TABLE tmp_s4e_airway_events
ON COMMIT PRESERVE ROWS AS
SELECT
    rc.patientunitstayid,
    COALESCE(
        rc.respcarestatusoffset,
        rc.ventstartoffset
    )::integer AS offset_min,
    LOWER(TRIM(COALESCE(rc.airwaytype, ''))) AS airwaytype
FROM eicu_crd.respiratorycare AS rc
INNER JOIN tmp_s4e_basic AS b
    ON b.patientunitstayid = rc.patientunitstayid
WHERE COALESCE(
          rc.respcarestatusoffset,
          rc.ventstartoffset
      ) BETWEEN 0 AND 360
  AND rc.airwaytype IS NOT NULL
  AND (
        LOWER(TRIM(rc.airwaytype)) IN (
            'oral ett',
            'nasal ett',
            'cricothyrotomy',
            'double-lumen tube'
        )
        OR LOWER(TRIM(rc.airwaytype)) LIKE '%endotracheal%'
        OR LOWER(TRIM(rc.airwaytype)) LIKE '%oral ett%'
        OR LOWER(TRIM(rc.airwaytype)) LIKE '%nasal ett%'
      );

CREATE INDEX tmp_s4e_airway_events_stay_time_idx
    ON tmp_s4e_airway_events (patientunitstayid, offset_min);
ANALYZE tmp_s4e_airway_events;

CREATE TEMP TABLE tmp_s4e_airway_status
ON COMMIT PRESERVE ROWS AS
SELECT
    b.patientunitstayid,

    MAX(
        CASE
            WHEN a.offset_min BETWEEN 120 AND 360
            THEN 1 ELSE 0
        END
    )::integer AS recent_invasive_airway_6h,

    MAX(
        CASE
            WHEN a.offset_min BETWEEN 0 AND 360
            THEN 1 ELSE 0
        END
    )::integer AS invasive_airway_any_0_6h_qc,

    MAX(a.offset_min) FILTER (
        WHERE a.offset_min BETWEEN 120 AND 360
    )::integer AS invasive_airway_offset_6h

FROM tmp_s4e_basic AS b
LEFT JOIN tmp_s4e_airway_events AS a
    ON a.patientunitstayid = b.patientunitstayid
GROUP BY b.patientunitstayid;

CREATE UNIQUE INDEX tmp_s4e_airway_status_stay_idx
    ON tmp_s4e_airway_status (patientunitstayid);
ANALYZE tmp_s4e_airway_status;

-- ============================================================================
-- STEP 13. Final IMV status at +6 h
--
-- Preserve the historical CASE rule: a zero value of the availability
-- indicator produces NULL IMV status. If the availability indicator is NULL,
-- the CASE falls through to the evidence hierarchy (SQL three-valued logic).
-- This is not confirmation of survival, presence in ICU or absence of IMV.
-- imv_any_0_6h_qc describes documented evidence over the early window.
-- ============================================================================
CREATE TEMP TABLE tmp_s4e_imv
ON COMMIT PRESERVE ROWS AS
SELECT
    b.patientunitstayid,

    CASE
        WHEN b.alive_hospitalized_in_icu_at_6h <> 1
        THEN NULL

        WHEN r.support_state IN ('NIV', 'NOT_IMV')
        THEN 0

        WHEN r.support_state = 'IMV'
        THEN 1

        WHEN COALESCE(iv.interval_supports_imv_6h, 0) = 1
        THEN 1

        WHEN COALESCE(aw.recent_invasive_airway_6h, 0) = 1
        THEN 1

        ELSE 0
    END::integer AS imv_status_6h,

    CASE
        WHEN r.support_state IS NOT NULL
        THEN 'latest_respchart_state'
        WHEN COALESCE(iv.interval_supports_imv_6h, 0) = 1
        THEN 'respiratorycare_interval'
        WHEN COALESCE(aw.recent_invasive_airway_6h, 0) = 1
        THEN 'recent_invasive_airway'
        ELSE 'no_active_imv_evidence'
    END AS imv_status_source_6h,

    r.support_state AS latest_support_state_6h_qc,
    r.evidence_offset_min AS imv_evidence_offset_6h,

    COALESCE(
        r.imv_niv_same_offset_overlap_qc,
        0
    )::integer AS imv_niv_same_offset_overlap_6h_qc,

    CASE
        WHEN r.support_state IS NULL
         AND COALESCE(iv.interval_supports_imv_6h, 0) = 0
         AND COALESCE(aw.recent_invasive_airway_6h, 0) = 0
        THEN 1 ELSE 0
    END::integer AS no_direct_imv_status_evidence_6h_qc,

    CASE
        WHEN EXISTS (
            SELECT 1
            FROM tmp_s4e_resp_state_at_offset AS rs
            WHERE rs.patientunitstayid = b.patientunitstayid
              AND rs.offset_min BETWEEN 0 AND 360
              AND rs.has_imv_evidence = 1
        )
          OR COALESCE(iv.interval_any_imv_0_6h_qc, 0) = 1
          OR COALESCE(aw.invasive_airway_any_0_6h_qc, 0) = 1
        THEN 1
        ELSE 0
    END::integer AS imv_any_0_6h_qc

FROM tmp_s4e_basic AS b
LEFT JOIN tmp_s4e_latest_resp_state_6h AS r
    ON r.patientunitstayid = b.patientunitstayid
LEFT JOIN tmp_s4e_respcare_status AS iv
    ON iv.patientunitstayid = b.patientunitstayid
LEFT JOIN tmp_s4e_airway_status AS aw
    ON aw.patientunitstayid = b.patientunitstayid;

CREATE UNIQUE INDEX tmp_s4e_imv_stay_idx
    ON tmp_s4e_imv (patientunitstayid);
ANALYZE tmp_s4e_imv;

-- ============================================================================
-- STEP 14. Historical NIV evidence during ICU 0-6 h
--
-- Broad user-supplied mapping retained from the locked support code.
-- NIV and IMV are not forced to be mutually exclusive.
-- ============================================================================
CREATE TEMP TABLE tmp_s4e_niv
ON COMMIT PRESERVE ROWS AS
SELECT
    b.patientunitstayid,

    MAX(
        CASE
            WHEN r.offset_min BETWEEN 0 AND 360
             AND (
                    r.label IN (
                        'non-invasive ventilation mode',
                        'bipap delivery mode',
                        'cpap'
                    )
                    OR r.label LIKE '%non-invasive%'
                    OR r.label LIKE '%non invasive%'
                    OR r.label LIKE '%bipap%'
                    OR r.label LIKE '%bi-pap%'
                    OR r.label LIKE '%cpap%'
                    OR r.value LIKE '%bipap%'
                    OR r.value LIKE '%bi-pap%'
                    OR r.value LIKE '%cpap%'
                    OR r.value LIKE '%avaps%'
                    OR r.value LIKE '%s/t%'
                    OR r.value LIKE '%facial bipap mask%'
                    OR r.value LIKE '%nasal bipap mask%'
                 )
            THEN 1
            ELSE 0
        END
    )::integer AS niv_any_0_6h,

    COUNT(*) FILTER (
        WHERE r.offset_min BETWEEN 0 AND 360
          AND (
                r.label IN (
                    'non-invasive ventilation mode',
                    'bipap delivery mode',
                    'cpap'
                )
                OR r.label LIKE '%non-invasive%'
                OR r.label LIKE '%non invasive%'
                OR r.label LIKE '%bipap%'
                OR r.label LIKE '%bi-pap%'
                OR r.label LIKE '%cpap%'
                OR r.value LIKE '%bipap%'
                OR r.value LIKE '%bi-pap%'
                OR r.value LIKE '%cpap%'
                OR r.value LIKE '%avaps%'
                OR r.value LIKE '%s/t%'
                OR r.value LIKE '%facial bipap mask%'
                OR r.value LIKE '%nasal bipap mask%'
              )
    )::integer AS niv_record_count_0_6h

FROM tmp_s4e_basic AS b
LEFT JOIN tmp_s4e_respchart_events AS r
    ON r.patientunitstayid = b.patientunitstayid
GROUP BY b.patientunitstayid;

CREATE UNIQUE INDEX tmp_s4e_niv_stay_idx
    ON tmp_s4e_niv (patientunitstayid);
ANALYZE tmp_s4e_niv;

-- ============================================================================
-- STEP 15. Historical vasopressor evidence during ICU 0-6 h
--
-- Included:
--   norepinephrine, epinephrine, vasopressin, phenylephrine, dopamine.
-- Excluded:
--   dobutamine and milrinone.
-- ============================================================================
CREATE TEMP TABLE tmp_s4e_vaso_med_events
ON COMMIT PRESERVE ROWS AS
SELECT
    m.patientunitstayid,
    m.drugstartoffset::integer AS start_offset_min,
    NULLIF(m.drugstopoffset, 0)::integer AS stop_offset_min,
    LOWER(COALESCE(m.drugname, '')) AS drugname,
    m.drugnameid
FROM eicu_crd.medication AS m
INNER JOIN tmp_s4e_basic AS b
    ON b.patientunitstayid = m.patientunitstayid
WHERE m.drugstartoffset IS NOT NULL
  AND (
        m.drugnameid IN (
            300001, 300130, 300140, 300166, 300352, 300509,
            300528, 300529, 300803, 300804, 300805, 300806,
            300807, 300808, 300809, 300810, 300811, 300812,
            300813, 301018, 301019, 301020, 301021, 301022,
            301023, 301024, 301025, 301103, 301104, 301105,
            301106, 301107, 301108, 301198, 301376
        )
        OR LOWER(COALESCE(m.drugname, '')) LIKE '%norepinephrine%'
        OR LOWER(COALESCE(m.drugname, '')) LIKE '%levophed%'
        OR LOWER(COALESCE(m.drugname, '')) LIKE '%epinephrine%'
        OR LOWER(COALESCE(m.drugname, '')) LIKE '%vasopressin%'
        OR LOWER(COALESCE(m.drugname, '')) LIKE '%phenylephrine%'
        OR LOWER(COALESCE(m.drugname, '')) LIKE '%neosynephrine%'
        OR LOWER(COALESCE(m.drugname, '')) LIKE '%neo-synephrine%'
        OR LOWER(COALESCE(m.drugname, '')) LIKE '%dopamine%'
      )
  AND LOWER(COALESCE(m.drugname, '')) NOT LIKE '%dobutamine%'
  AND LOWER(COALESCE(m.drugname, '')) NOT LIKE '%milrinone%';

CREATE INDEX tmp_s4e_vaso_med_stay_time_idx
    ON tmp_s4e_vaso_med_events (
        patientunitstayid, start_offset_min, stop_offset_min
    );
ANALYZE tmp_s4e_vaso_med_events;

CREATE TEMP TABLE tmp_s4e_vaso_inf_events
ON COMMIT PRESERVE ROWS AS
SELECT
    i.patientunitstayid,
    i.infusionoffset::integer AS infusion_offset_min,
    LOWER(COALESCE(i.drugname, '')) AS drugname
FROM eicu_crd.infusiondrug AS i
INNER JOIN tmp_s4e_basic AS b
    ON b.patientunitstayid = i.patientunitstayid
WHERE i.infusionoffset IS NOT NULL
  AND (
        LOWER(COALESCE(i.drugname, '')) LIKE '%norepinephrine%'
        OR LOWER(COALESCE(i.drugname, '')) LIKE '%levophed%'
        OR LOWER(COALESCE(i.drugname, '')) LIKE '%epinephrine%'
        OR LOWER(COALESCE(i.drugname, '')) LIKE '%vasopressin%'
        OR LOWER(COALESCE(i.drugname, '')) LIKE '%phenylephrine%'
        OR LOWER(COALESCE(i.drugname, '')) LIKE '%neosynephrine%'
        OR LOWER(COALESCE(i.drugname, '')) LIKE '%neo-synephrine%'
        OR LOWER(COALESCE(i.drugname, '')) LIKE '%dopamine%'
      )
  AND LOWER(COALESCE(i.drugname, '')) NOT LIKE '%dobutamine%'
  AND LOWER(COALESCE(i.drugname, '')) NOT LIKE '%milrinone%';

CREATE INDEX tmp_s4e_vaso_inf_stay_time_idx
    ON tmp_s4e_vaso_inf_events (
        patientunitstayid, infusion_offset_min
    );
ANALYZE tmp_s4e_vaso_inf_events;

CREATE TEMP TABLE tmp_s4e_vasopressor
ON COMMIT PRESERVE ROWS AS
SELECT
    b.patientunitstayid,

    CASE
        WHEN EXISTS (
            SELECT 1
            FROM tmp_s4e_vaso_med_events AS m
            WHERE m.patientunitstayid = b.patientunitstayid
              AND (
                    (
                        m.stop_offset_min IS NOT NULL
                        AND m.start_offset_min <= 360
                        AND m.stop_offset_min >= 0
                    )
                    OR
                    (
                        m.stop_offset_min IS NULL
                        AND m.start_offset_min BETWEEN 0 AND 360
                    )
                  )
        )
        OR EXISTS (
            SELECT 1
            FROM tmp_s4e_vaso_inf_events AS i
            WHERE i.patientunitstayid = b.patientunitstayid
              AND i.infusion_offset_min BETWEEN 0 AND 360
        )
        THEN 1
        ELSE 0
    END::integer AS vasopressor_any_0_6h,

    CASE
        WHEN EXISTS (
            SELECT 1
            FROM tmp_s4e_vaso_med_events AS m
            WHERE m.patientunitstayid = b.patientunitstayid
              AND (
                    (
                        m.stop_offset_min IS NOT NULL
                        AND m.start_offset_min <= 360
                        AND m.stop_offset_min >= 0
                    )
                    OR
                    (
                        m.stop_offset_min IS NULL
                        AND m.start_offset_min BETWEEN 0 AND 360
                    )
                  )
        )
        THEN 1
        ELSE 0
    END::integer AS vasopressor_medication_any_0_6h,

    CASE
        WHEN EXISTS (
            SELECT 1
            FROM tmp_s4e_vaso_inf_events AS i
            WHERE i.patientunitstayid = b.patientunitstayid
              AND i.infusion_offset_min BETWEEN 0 AND 360
        )
        THEN 1
        ELSE 0
    END::integer AS vasopressor_infusion_any_0_6h

FROM tmp_s4e_basic AS b;

CREATE UNIQUE INDEX tmp_s4e_vasopressor_stay_idx
    ON tmp_s4e_vasopressor (patientunitstayid);
ANALYZE tmp_s4e_vasopressor;

-- ============================================================================
-- STEP 16. Final one-row-per-patient dataset
-- ============================================================================
CREATE TEMP TABLE tmp_s4e_final
ON COMMIT PRESERVE ROWS AS
SELECT
    -- IDs
    b.uniquepid,
    b.patienthealthsystemstayid,
    b.patientunitstayid,
    b.hospitalid,

    -- Primary Supplementary Table S2 grouping variable
    bg.complete_paired_bg_available,
    CASE
        WHEN bg.complete_paired_bg_available = 1
        THEN 'Complete paired early blood gas available'
        ELSE 'No complete paired early blood gas available'
    END AS paired_bg_group,

    -- Blood-gas availability and cohort-flow QC
    bg.any_early_bg_component_available,
    (1 - bg.any_early_bg_component_available)::integer
        AS no_early_bg_component_available,
    bg.any_valid_early_bg_component_available,
    bg.early_bg_offset_n,
    bg.early_bg_raw_ph_offset_n,
    bg.early_bg_raw_paco2_offset_n,
    bg.early_bg_raw_component_offset_n,
    bg.early_bg_valid_ph_offset_n,
    bg.early_bg_valid_paco2_offset_n,
    bg.early_bg_valid_component_offset_n,
    bg.complete_paired_bg_n,
    bg.valid_ph_only_bg_offset_n,
    bg.valid_paco2_only_bg_offset_n,
    bg.raw_component_but_no_valid_component_offset_n,

    CASE
        WHEN bg.complete_paired_bg_available = 1
            THEN 'Complete same-offset valid pH/PaCO2 pair available'
        WHEN bg.early_bg_raw_component_offset_n = 0
            THEN 'No pH or PaCO2 component recorded'
        WHEN bg.early_bg_valid_component_offset_n = 0
            THEN 'pH/PaCO2 records present but all values invalid or out of range'
        WHEN bg.valid_ph_only_bg_offset_n > 0
         AND bg.valid_paco2_only_bg_offset_n = 0
            THEN 'Valid pH only; valid PaCO2 absent'
        WHEN bg.valid_paco2_only_bg_offset_n > 0
         AND bg.valid_ph_only_bg_offset_n = 0
            THEN 'Valid PaCO2 only; valid pH absent'
        WHEN bg.valid_ph_only_bg_offset_n > 0
         AND bg.valid_paco2_only_bg_offset_n > 0
            THEN 'Valid pH and PaCO2 present only at separate/incomplete offsets'
        ELSE 'Other incomplete valid pH/PaCO2 pattern'
    END AS blood_gas_availability_pattern,

    CASE
        WHEN bg.complete_paired_bg_available = 0
         AND bg.early_bg_raw_component_offset_n > 0
        THEN 1
        ELSE 0
    END::integer AS recorded_components_without_complete_valid_pair,

    CASE
        WHEN bg.complete_paired_bg_available = 0
         AND bg.early_bg_valid_component_offset_n > 0
        THEN 1
        ELSE 0
    END::integer AS valid_components_without_complete_pair,

    -- Closest offset containing either raw component.
    ca.closest_any_bg_component_offset_min,
    ca.closest_any_bg_position,
    ca.closest_any_bg_component_pattern,
    ca.closest_any_bg_ph_raw,
    ca.closest_any_bg_paco2_raw,
    ca.closest_any_bg_ph,
    ca.closest_any_bg_paco2,

    -- Closest complete same-offset valid pair.
    cp.closest_paired_bg_offset_min,
    cp.closest_paired_bg_position,
    cp.closest_paired_ph,
    cp.closest_paired_paco2,
    COALESCE(
        cp.closest_paired_bg_hypercapnic_acidosis,
        0
    )::integer AS closest_paired_bg_hypercapnic_acidosis,

    -- Demographics and admission characteristics
    b.age,
    b.gender,
    b.female,
    b.ethnicity,
    b.unittype,
    b.unitadmitsource,
    b.unitstaytype,
    b.apacheadmissiondx,

    -- Discharge fields and exact +6 h availability
    b.hospitaladmitoffset,
    b.unitdischargeoffset,
    b.hospitaldischargeoffset,
    b.unitdischargelocation,
    b.hospitaldischargelocation,
    b.unitdischargestatus,
    b.hospitaldischargestatus,
    b.alive_hospitalized_in_icu_at_6h,

    -- Core early physiology
    v.hr_median_0_6h,
    v.rr_last_0_6h,
    v.spo2_median_0_6h,
    g.gcs_last_0_6h,
    lab.bun_last_m6_to_p6h,

    -- Core support variables
    imv.imv_status_6h,
    COALESCE(niv.niv_any_0_6h, 0)::integer AS niv_any_0_6h,
    COALESCE(vaso.vasopressor_any_0_6h, 0)::integer
        AS vasopressor_any_0_6h,

    -- Core outcomes
    b.icu_mortality,
    b.hospital_mortality,
    b.icu_los_days,
    b.hospital_los_days,

    -- Optional early laboratory descriptors
    lab.hemoglobin_last_m6_to_p6h,
    lab.wbc_last_m6_to_p6h,

    -- Vital/GCS/lab timing and counts
    v.hr_n_0_6h,
    v.rr_n_0_6h,
    v.spo2_n_0_6h,
    v.rr_last_offset_0_6h,

    g.gcs_last_offset_0_6h,
    g.gcs_source,
    g.gcs_eye,
    g.gcs_verbal,
    g.gcs_motor,

    lab.bun_last_offset_m6_to_p6h,
    lab.hemoglobin_last_offset_m6_to_p6h,
    lab.wbc_last_offset_m6_to_p6h,
    lab.bun_n_m6_to_p6h,
    lab.hemoglobin_n_m6_to_p6h,
    lab.wbc_n_m6_to_p6h,

    -- Respiratory-support QC
    imv.imv_status_source_6h,
    imv.latest_support_state_6h_qc,
    imv.imv_evidence_offset_6h,
    imv.imv_niv_same_offset_overlap_6h_qc,
    imv.no_direct_imv_status_evidence_6h_qc,
    imv.imv_any_0_6h_qc,
    COALESCE(niv.niv_record_count_0_6h, 0)::integer
        AS niv_record_count_0_6h,

    -- Vasopressor-source QC
    vaso.vasopressor_medication_any_0_6h,
    vaso.vasopressor_infusion_any_0_6h,

    -- Missingness flags for core S2 variables
    CASE WHEN v.hr_median_0_6h IS NULL
         THEN 1 ELSE 0 END::integer AS hr_missing,

    CASE WHEN v.rr_last_0_6h IS NULL
         THEN 1 ELSE 0 END::integer AS rr_missing,

    CASE WHEN v.spo2_median_0_6h IS NULL
         THEN 1 ELSE 0 END::integer AS spo2_missing,

    CASE WHEN g.gcs_last_0_6h IS NULL
         THEN 1 ELSE 0 END::integer AS gcs_missing,

    CASE WHEN lab.bun_last_m6_to_p6h IS NULL
         THEN 1 ELSE 0 END::integer AS bun_missing,

    CASE WHEN imv.imv_status_6h IS NULL
         THEN 1 ELSE 0 END::integer AS imv_status_6h_missing,

    (
        CASE WHEN v.hr_median_0_6h IS NULL THEN 1 ELSE 0 END +
        CASE WHEN v.rr_last_0_6h IS NULL THEN 1 ELSE 0 END +
        CASE WHEN v.spo2_median_0_6h IS NULL THEN 1 ELSE 0 END +
        CASE WHEN g.gcs_last_0_6h IS NULL THEN 1 ELSE 0 END +
        CASE WHEN lab.bun_last_m6_to_p6h IS NULL THEN 1 ELSE 0 END
    )::integer AS core_variable_missing_n,

    CASE
        WHEN v.hr_median_0_6h IS NULL
          OR v.rr_last_0_6h IS NULL
          OR v.spo2_median_0_6h IS NULL
          OR g.gcs_last_0_6h IS NULL
          OR lab.bun_last_m6_to_p6h IS NULL
        THEN 1
        ELSE 0
    END::integer AS any_core_variable_missing,

    COUNT(*) OVER ()::integer AS total_first_copd_icu_n_qc

FROM tmp_s4e_basic AS b
INNER JOIN tmp_s4e_bg_summary AS bg
    ON bg.patientunitstayid = b.patientunitstayid
LEFT JOIN tmp_s4e_closest_any_bg_component AS ca
    ON ca.patientunitstayid = b.patientunitstayid
LEFT JOIN tmp_s4e_closest_paired_bg AS cp
    ON cp.patientunitstayid = b.patientunitstayid
LEFT JOIN tmp_s4e_vitals AS v
    ON v.patientunitstayid = b.patientunitstayid
LEFT JOIN tmp_s4e_gcs_last AS g
    ON g.patientunitstayid = b.patientunitstayid
LEFT JOIN tmp_s4e_lab_summary AS lab
    ON lab.patientunitstayid = b.patientunitstayid
LEFT JOIN tmp_s4e_imv AS imv
    ON imv.patientunitstayid = b.patientunitstayid
LEFT JOIN tmp_s4e_niv AS niv
    ON niv.patientunitstayid = b.patientunitstayid
LEFT JOIN tmp_s4e_vasopressor AS vaso
    ON vaso.patientunitstayid = b.patientunitstayid;

CREATE UNIQUE INDEX tmp_s4e_final_stay_idx
    ON tmp_s4e_final (patientunitstayid);
ANALYZE tmp_s4e_final;

-- ============================================================================
-- STEP 17. Final export
--
-- One row per selected index ICU stay.
-- Export this result to CSV/XLSX and use it to construct Supplementary Table S2.
-- ============================================================================
SELECT *
FROM tmp_s4e_final
ORDER BY
    complete_paired_bg_available DESC,
    uniquepid,
    patienthealthsystemstayid,
    patientunitstayid;

-- ============================================================================
-- OPTIONAL QC QUERIES
-- Run separately after the main extraction if desired.
-- ============================================================================

-- A. Primary complete-paired-BG availability counts
-- SELECT
--     complete_paired_bg_available,
--     paired_bg_group,
--     COUNT(*) AS n
-- FROM tmp_s4e_final
-- GROUP BY complete_paired_bg_available, paired_bg_group
-- ORDER BY complete_paired_bg_available DESC;

-- B. Detailed blood-gas availability-pattern counts
-- SELECT
--     complete_paired_bg_available,
--     blood_gas_availability_pattern,
--     COUNT(*) AS n,
--     ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 2) AS percent
-- FROM tmp_s4e_final
-- GROUP BY
--     complete_paired_bg_available,
--     blood_gas_availability_pattern
-- ORDER BY
--     complete_paired_bg_available DESC,
--     n DESC;

-- C. Flowchart audit: raw/valid components, complete valid pair,
--    incomplete components and closest-pair hypercapnic acidosis
-- SELECT
--     COUNT(*) AS total_first_copd_icu,
--     SUM(any_early_bg_component_available)
--         AS with_any_recorded_early_bg_component,
--     SUM(no_early_bg_component_available)
--         AS without_any_recorded_early_bg_component,
--     SUM(any_valid_early_bg_component_available)
--         AS with_any_valid_early_bg_component,
--     SUM(complete_paired_bg_available)
--         AS with_complete_valid_paired_bg,
--     SUM(1 - complete_paired_bg_available)
--         AS without_complete_valid_paired_bg,
--     SUM(recorded_components_without_complete_valid_pair)
--         AS recorded_components_without_complete_valid_pair,
--     SUM(valid_components_without_complete_pair)
--         AS valid_components_without_complete_pair,
--     SUM(closest_paired_bg_hypercapnic_acidosis)
--         AS closest_pair_hypercapnic_acidosis
-- FROM tmp_s4e_final;

-- D. Blood-gas offset counts and timing by primary group
-- SELECT
--     complete_paired_bg_available,
--     paired_bg_group,
--     COUNT(*) AS n,
--     PERCENTILE_CONT(0.5) WITHIN GROUP (
--         ORDER BY early_bg_offset_n
--     ) AS median_early_bg_offset_n,
--     PERCENTILE_CONT(0.5) WITHIN GROUP (
--         ORDER BY complete_paired_bg_n
--     ) AS median_complete_paired_bg_n,
--     PERCENTILE_CONT(0.5) WITHIN GROUP (
--         ORDER BY ABS(closest_any_bg_component_offset_min)
--     ) FILTER (
--         WHERE closest_any_bg_component_offset_min IS NOT NULL
--     ) AS median_absolute_minutes_to_closest_any_component,
--     PERCENTILE_CONT(0.5) WITHIN GROUP (
--         ORDER BY ABS(closest_paired_bg_offset_min)
--     ) FILTER (
--         WHERE closest_paired_bg_offset_min IS NOT NULL
--     ) AS median_absolute_minutes_to_closest_complete_pair
-- FROM tmp_s4e_final
-- GROUP BY complete_paired_bg_available, paired_bg_group
-- ORDER BY complete_paired_bg_available DESC;

-- E. Core-variable missingness by complete-paired-BG group
-- SELECT
--     complete_paired_bg_available,
--     paired_bg_group,
--     COUNT(*) AS n,
--     AVG(hr_missing::numeric) AS hr_missing_rate,
--     AVG(rr_missing::numeric) AS rr_missing_rate,
--     AVG(spo2_missing::numeric) AS spo2_missing_rate,
--     AVG(gcs_missing::numeric) AS gcs_missing_rate,
--     AVG(bun_missing::numeric) AS bun_missing_rate,
--     AVG(any_core_variable_missing::numeric)
--         AS any_core_variable_missing_rate,
--     AVG(core_variable_missing_n::numeric)
--         AS mean_number_of_missing_core_variables,
--     AVG(imv_status_6h_missing::numeric)
--         AS imv_status_6h_missing_rate
-- FROM tmp_s4e_final
-- GROUP BY complete_paired_bg_available, paired_bg_group
-- ORDER BY complete_paired_bg_available DESC;

-- F. Exact +6 h IMV-status denominator by complete-paired-BG group
-- SELECT
--     complete_paired_bg_available,
--     paired_bg_group,
--     COUNT(*) AS group_n,
--     COUNT(imv_status_6h) AS imv_status_evaluable_n,
--     COUNT(*) FILTER (
--         WHERE imv_status_6h IS NULL
--     ) AS imv_status_missing_n,
--     SUM(imv_status_6h) FILTER (
--         WHERE imv_status_6h IS NOT NULL
--     ) AS imv_at_6h_n,
--     AVG(imv_status_6h::numeric) FILTER (
--         WHERE imv_status_6h IS NOT NULL
--     ) AS imv_at_6h_rate
-- FROM tmp_s4e_final
-- GROUP BY complete_paired_bg_available, paired_bg_group
-- ORDER BY complete_paired_bg_available DESC;

-- G. Hospital-level distribution of complete paired BG availability
-- SELECT
--     hospitalid,
--     COUNT(*) AS first_copd_icu_n,
--     SUM(complete_paired_bg_available) AS complete_paired_bg_n,
--     AVG(complete_paired_bg_available::numeric)
--         AS complete_paired_bg_rate
-- FROM tmp_s4e_final
-- GROUP BY hospitalid
-- ORDER BY first_copd_icu_n DESC, hospitalid;

-- H. Optional audit of the historical +6 h availability/IMV NULL convention.
-- SELECT
--     alive_hospitalized_in_icu_at_6h,
--     COUNT(*) AS n,
--     COUNT(imv_status_6h) AS imv_status_nonmissing_n,
--     COUNT(*) FILTER (WHERE imv_status_6h = 1) AS documented_imv_n
-- FROM tmp_s4e_final
-- GROUP BY alive_hospitalized_in_icu_at_6h
-- ORDER BY alive_hospitalized_in_icu_at_6h NULLS LAST;
