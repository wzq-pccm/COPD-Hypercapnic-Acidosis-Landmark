-- ============================================================================
-- 11_EICU_Treatment_and_Source_QC.sql
-- Public-release analysis code for eICU-CRD v2.0
--
-- Study:
-- Comparative prognostic performance of later versus earlier clinical
-- information in ICU patients with COPD and documented hypercapnic acidosis:
-- a paired landmark analysis with external validation
--
-- PURPOSE
--   Integrated treatment/source quality-control module used during revision.
--   It preserves the original primary-model GCS and IMV definitions while
--   adding source audits and revised descriptive evidence for NIV and
--   vasopressor use, selected sedative/analgesic documentation, lactate
--   availability, entry-time IMV proxies, and Supplementary Table S2 counts.
--
-- IMPORTANT ANALYTIC BOUNDARIES
--   1. The primary prediction-model GCS and IMV variables are NOT redefined by
--      this module. Revised source-derived fields are audit/supporting fields.
--   2. Corrected NIV and vasopressor indicators describe documented evidence;
--      they are not verified treatment incidence or duration.
--   3. Lactate is assessed for availability/source QC and is not added to the
--      primary prediction models.
--   4. Entry-restricted IMV fields are timing proxies for sensitivity/QC and
--      do not replace the original IMV predictors.
--   5. S2 aggregate counts are repeated on every final landmark row. Read one
--      copy only; do not sum these constants across patients.
--   6. Patient-level data are not part of the public repository.
--
-- COHORT / DIAGNOSIS DEFINITION
--   COPD-related ICU stays are identified directly at patientunitstayid level
--   from eicu_crd.diagnosis using:
--     ICD-9-CM 491.20, 491.21
--     ICD-10-CM J44.9, J44.1
--   No local diagnosis dictionary is required.
--
-- EXPECTED LANDMARK-COHORT QC (current study snapshot)
--   Landmark cohort:                         2,112
--   28-day post-landmark in-hospital deaths:   249
--   Legacy NIV evidence, 0-6 h:                195
--   Revised documented NIV evidence, 0-6 h:    736
--   Legacy vasopressor evidence, 0-6 h:         315
--   Revised vasopressor evidence, 0-6 h:        252
--   Original IMV positive at 12 h / 24 h:   520 / 453
--   Lactate available by 12 h / 24 h:       991 / 1,029
--   Entry-restricted IMV proxy 12 h / 24 h: 143 / 131
--
-- EXPECTED S2 QC (index cohort)
--   Index ICU stays:                         9,868
--   With paired early blood gas:             5,695
--   Without paired early blood gas:          4,173
--   Revised NIV evidence, with/without BG: 1,648 / 584
--   Revised vasopressor evidence, with/without BG: 649 / 224
--
-- OUTPUT
--   One result set; one row per common 24-h landmark stay.
--   Expected rows: 2,112
--   Expected columns in the current R0 interface: 606
--   Suggested export filename: EICU-E.xlsx (or lossless CSV equivalent).
--
-- RUNNING NOTES
--   * PostgreSQL; run the complete script in one session.
--   * Temporary tables are session-scoped.
--   * The SQL below is retained exactly from the final revision module
--     EICU-E-v2_Final_Treatment_Source_QC.sql; this public-release header does
--     not change executable analysis logic.
--   * Database execution should be followed by the R0 schema/count/QC gates.
-- ============================================================================

-- ============================================================================
-- EICU-E-v2 FINAL: integrated treatment/source audit and corrected descriptors
-- PostgreSQL / eICU-CRD v2.0. Run the entire script in ONE independent session.
-- ONE final result set, one row per original 24h landmark stay (expected 2112).
-- This file replaces E-v1. No external temp tables, no supplementary E run.
--
-- Steps 1-5: unchanged standard-ICD A1 cohort (index expected 9868).
-- Steps 6-15: preserve validated GCS/IMV, legacy NIV/vasopressor audit,
-- selected sedation/analgesia and lactate. Source scans for NIV/vasopressors
-- also include the entire index cohort through 6h for Supplementary Table S2.
-- Steps 15A-15G: corrected, NAME-BASED vasopressor evidence, specific NIV
-- chart evidence and validated treatment paths, same-offset conflicts,
-- retrospective IMV interval/airway corroboration, and S2 group summaries.
--
-- IMPORTANT REPORTING RULES
--   * Legacy broad NIV and drug-ID-based vasopressor counts are QC only.
--   * Corrected NIV = specific unconflicted device/mode evidence OR one of
--     the observed structured NIV treatment paths. These are documented
--     evidence, NOT confirmed treatment duration, and treatmentoffset is
--     documentation time. Report sources separately; no gold standard.
--   * Corrected vasopressor = valid noncancelled systemic/parenteral order
--     OR a positive, unconflicted drug/pump rate for one of the five agents.
--     Orders are not proof of administration; report infusion-only too.
--     Name matching never uses local drugnameid for eligibility.
--   * IMV/GCS used in the primary prediction models remain exactly original.
--     New airway and entry-time evidence is audit/proxy only; lack of
--     recorded support does NOT establish absence of true ventilation.
--   * S2 counts (with/without paired early BG) are repeated on each of the
--     2112 output rows; use one copy, NOT a sum across main-cohort rows.
--   * Original 28-day post-landmark outcome is unchanged (249 events).
--   * No local PostgreSQL execution here. Verify labels, counts and scope.
-- Sources: existing E-v1, EICU-02, EICU-06 and actual E-v1 exported labels;
-- https://eicu.mit.edu/eicutables/respiratorycharting/
-- https://eicu.mit.edu/eicutables/respiratorycare/
-- https://eicu.mit.edu/eicutables/treatment/
-- https://eicu.mit.edu/eicutables/medication/
-- https://eicu.mit.edu/eicutables/infusiondrug/
-- https://eicu.mit.edu/eicutables/lab/
-- ============================================================================
-- STEP 0. Drop only temporary tables from this script.
DROP TABLE IF EXISTS pg_temp.tmp_eicu_e_v2_s2;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_e_v2_imv_audit;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_e_v2_corrected;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_e_v2_vaso_inf_state;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_e_v2_vaso_med;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_e_v2_niv_chart;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_e_v2_targets;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_e_v2_scope;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_e_long;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_e_airway_known;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_e_resp_states_known;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_e_lactate;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_e_infusion_state;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_e_infusion;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_e_med;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_e_interval_record;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_e_treatment;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_e_resp_raw;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_d_support;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_d_airway;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_d_vent_intervals;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_d_resp_states;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_e_targets;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_d_targets;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_d_gcs_offsets;
DROP TABLE IF EXISTS pg_temp.tmp_eicu_d_nurse;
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



-- ============================================================================
-- E-v2 source scope: full index cohort at 6h; landmark cohort through 24h.
CREATE TEMP TABLE tmp_eicu_e_v2_scope ON COMMIT PRESERVE ROWS AS
SELECT b.patientunitstayid,
       (c.patientunitstayid IS NOT NULL)::integer AS in_landmark,
       CASE WHEN c.patientunitstayid IS NOT NULL THEN 1440 ELSE 360 END AS max_offset_min
FROM tmp_eicu_l24_basic b
LEFT JOIN tmp_eicu_l24_cohort c USING(patientunitstayid);
CREATE UNIQUE INDEX tmp_eicu_e_v2_scope_idx ON tmp_eicu_e_v2_scope(patientunitstayid);
ANALYZE tmp_eicu_e_v2_scope;

-- STEP 6. GCS nursing documentation, preserving raw labels/values and offsets
-- ============================================================================
CREATE TEMP TABLE tmp_eicu_d_nurse ON COMMIT PRESERVE ROWS AS
WITH raw AS (
    SELECT c.patientunitstayid,
           nc.nursingchartid,
           nc.nursingchartoffset AS offset_min,
           nc.nursingchartentryoffset AS entry_offset_min,
           LOWER(TRIM(COALESCE(nc.nursingchartcelltypecat,''))) AS category,
           LOWER(TRIM(COALESCE(nc.nursingchartcelltypevallabel,''))) AS label,
           LOWER(TRIM(COALESCE(nc.nursingchartcelltypevalname,''))) AS name,
           TRIM(COALESCE(nc.nursingchartvalue,'')) AS raw_value,
           CASE WHEN TRIM(COALESCE(nc.nursingchartvalue,'')) ~ '^[0-9]+([.][0-9]+)?$'
                THEN TRIM(nc.nursingchartvalue)::numeric END AS numeric_value
    FROM tmp_eicu_l24_cohort c
    JOIN eicu_crd.nursecharting nc
      ON nc.patientunitstayid=c.patientunitstayid
     AND nc.nursingchartoffset BETWEEN 0 AND 1440
    WHERE LOWER(TRIM(COALESCE(nc.nursingchartcelltypevallabel,''))) LIKE '%glasgow%'
       OR LOWER(TRIM(COALESCE(nc.nursingchartcelltypevalname,''))) LIKE '%glasgow%'
       OR LOWER(TRIM(COALESCE(nc.nursingchartcelltypevalname,''))) LIKE '%gcs%'
       OR LOWER(TRIM(COALESCE(nc.nursingchartcelltypevallabel,'')))
            IN ('best eye response','best verbal response','best motor response')
       OR LOWER(TRIM(COALESCE(nc.nursingchartcelltypevalname,'')))
            IN ('best eye response','best verbal response','best motor response')
), roles AS (
    SELECT r.*,
           (label LIKE '%glasgow%' OR name LIKE '%glasgow%' OR name LIKE '%gcs%')
               AS original_scope,
           CASE
             WHEN (label='glasgow coma score' AND name='gcs total')
               OR (label='score (glasgow coma scale)' AND name='value') THEN 'total'
             WHEN name IN ('eyes','eye','eye opening','gcs eye','gcs eyes','best eye response')
               OR name LIKE '%eye opening%' OR name LIKE '%gcs eye%'
               OR label LIKE '%eye opening%' OR label LIKE '%gcs eye%'
               OR label='best eye response' THEN 'eye'
             WHEN name IN ('verbal','verbal response','gcs verbal')
               OR name LIKE '%verbal%' OR label LIKE '%verbal%' THEN 'verbal'
             WHEN name IN ('motor','motor response','gcs motor')
               OR name LIKE '%motor%' OR label LIKE '%motor%' THEN 'motor'
             ELSE 'other'
           END AS role_qc
    FROM raw r
)
SELECT r.*,
       (role_qc IN ('verbal','total') AND (
          LOWER(raw_value) ~ '(intubat|trach|endotracheal|(^|[^a-z])ett([^a-z]|$))'
          OR LOWER(raw_value) ~ '^[0-9]+[ ]*t$'
       )) AS airway_text_flag,
       (role_qc <> 'other' AND LOWER(raw_value) ~ '(unable|unassess|not assess|not test|untest|cannot|can.t score|not scor|^nt$|^n/a$)')
          AS unable_text_flag,
       (role_qc <> 'other' AND LOWER(raw_value) ~ '(medication|sedat|paraly[sz]|neuromuscular)')
          AS medication_text_flag,
       (role_qc='verbal' AND numeric_value=1) AS verbal_numeric1_flag,
       (role_qc='verbal' AND raw_value<>'' AND numeric_value IS NULL) AS verbal_nonnumeric_flag
FROM roles r;
CREATE INDEX tmp_eicu_d_nurse_idx ON tmp_eicu_d_nurse(patientunitstayid,offset_min);
ANALYZE tmp_eicu_d_nurse;

-- ============================================================================
-- STEP 7. Reproduce original GCS and perform independent entry-time proxy QC
-- ============================================================================
CREATE TEMP TABLE tmp_eicu_d_gcs_offsets ON COMMIT PRESERVE ROWS AS
WITH gcs_raw AS MATERIALIZED (
    SELECT v.variant_cutoff, r.patientunitstayid, r.offset_min,
           r.entry_offset_min, r.nursingchartid, r.label, r.name,
           r.raw_value, r.numeric_value
    FROM tmp_eicu_d_nurse r
    CROSS JOIN (VALUES (0),(720),(1440)) v(variant_cutoff)
    WHERE r.original_scope
      AND (v.variant_cutoff=0 OR (r.offset_min<=v.variant_cutoff
                              AND r.entry_offset_min<=v.variant_cutoff))
),
recorded_total_ranked AS (
    SELECT
        variant_cutoff,
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,

        numeric_value::integer AS gcs_total,

        ROW_NUMBER() OVER (
            PARTITION BY
                variant_cutoff,
                patientunitstayid,
                offset_min

            ORDER BY
                entry_offset_min DESC NULLS LAST,
                nursingchartid DESC NULLS LAST
        ) AS rn

    FROM gcs_raw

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

gcs_total_recorded AS (
    SELECT
        variant_cutoff,
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,
        gcs_total

    FROM recorded_total_ranked

    WHERE rn = 1
),

-- =========================================================
-- Identify numeric GCS component records
--
-- Components:
--   Eye
--   Verbal
--   Motor
-- =========================================================
gcs_component_candidates AS (
    SELECT
        variant_cutoff,
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,

        CASE
            WHEN
                (
                       name IN (
                           'eyes',
                           'eye',
                           'eye opening',
                           'gcs eye',
                           'gcs eyes'
                       )
                    OR name LIKE '%eye opening%'
                    OR name LIKE '%gcs eye%'
                    OR label LIKE '%eye opening%'
                    OR label LIKE '%gcs eye%'
                )
                AND numeric_value BETWEEN 1 AND 4
            THEN 'eye'

            WHEN
                (
                       name IN (
                           'verbal',
                           'verbal response',
                           'gcs verbal'
                       )
                    OR name LIKE '%verbal%'
                    OR label LIKE '%verbal%'
                )
                AND numeric_value BETWEEN 1 AND 5
            THEN 'verbal'

            WHEN
                (
                       name IN (
                           'motor',
                           'motor response',
                           'gcs motor'
                       )
                    OR name LIKE '%motor%'
                    OR label LIKE '%motor%'
                )
                AND numeric_value BETWEEN 1 AND 6
            THEN 'motor'

            ELSE NULL
        END AS component_name,

        numeric_value::integer AS component_value

    FROM gcs_raw

    WHERE numeric_value IS NOT NULL
),

-- =========================================================
-- If duplicate values exist for a component at the same
-- offset, retain the latest entered record
-- =========================================================
gcs_component_ranked AS (
    SELECT
        variant_cutoff,
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,
        component_name,
        component_value,

        ROW_NUMBER() OVER (
            PARTITION BY
                variant_cutoff,
                patientunitstayid,
                offset_min,
                component_name

            ORDER BY
                entry_offset_min DESC NULLS LAST,
                nursingchartid DESC NULLS LAST
        ) AS rn

    FROM gcs_component_candidates

    WHERE component_name IS NOT NULL
),

gcs_component_latest AS (
    SELECT
        variant_cutoff,
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,
        component_name,
        component_value

    FROM gcs_component_ranked

    WHERE rn = 1
),

-- =========================================================
-- Pivot Eye, Verbal and Motor values at the same offset
-- =========================================================
gcs_components_at_offset AS (
    SELECT
        variant_cutoff,
        patientunitstayid,
        offset_min,

        MAX(entry_offset_min)
            AS latest_component_entry_offset_min,

        MAX(nursingchartid)
            AS latest_component_chart_id,

        MAX(
            CASE
                WHEN component_name = 'eye'
                    THEN component_value
            END
        ) AS gcs_eye,

        MAX(
            CASE
                WHEN component_name = 'verbal'
                    THEN component_value
            END
        ) AS gcs_verbal,

        MAX(
            CASE
                WHEN component_name = 'motor'
                    THEN component_value
            END
        ) AS gcs_motor

    FROM gcs_component_latest

    GROUP BY
        variant_cutoff,
        patientunitstayid,
        offset_min
),

-- =========================================================
-- Reconstruct total only when all three components exist
-- at exactly the same nursing-chart offset
-- =========================================================
gcs_component_total AS (
    SELECT
        variant_cutoff,
        patientunitstayid,
        offset_min,

        latest_component_entry_offset_min
            AS entry_offset_min,

        latest_component_chart_id
            AS nursingchartid,

        (
            gcs_eye
            + gcs_verbal
            + gcs_motor
        )::integer AS gcs_total

    FROM gcs_components_at_offset

    WHERE gcs_eye IS NOT NULL
      AND gcs_verbal IS NOT NULL
      AND gcs_motor IS NOT NULL

      AND (
            gcs_eye
            + gcs_verbal
            + gcs_motor
          ) BETWEEN 3 AND 15
),

-- =========================================================
-- Combine recorded and reconstructed totals
--
-- Priority at the same offset:
--   recorded total = priority 1
--   component sum  = priority 2
-- =========================================================
gcs_total_candidates AS (
    SELECT
        variant_cutoff,
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,
        gcs_total,
        1::integer AS source_priority

    FROM gcs_total_recorded

    UNION ALL

    SELECT
        variant_cutoff,
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,
        gcs_total,
        2::integer AS source_priority

    FROM gcs_component_total
),

-- =========================================================
-- At each offset, prefer recorded total over reconstructed
-- component total
-- =========================================================
gcs_at_offset AS (
    SELECT DISTINCT ON (
        variant_cutoff,
        patientunitstayid,
        offset_min
    )
        variant_cutoff,
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,
        gcs_total,
        source_priority

    FROM gcs_total_candidates

    ORDER BY
        variant_cutoff,
        patientunitstayid,
        offset_min,
        source_priority ASC,
        entry_offset_min DESC NULLS LAST,
        nursingchartid DESC NULLS LAST
),
component_entries AS (
    SELECT variant_cutoff, patientunitstayid, offset_min,
           COUNT(*)::integer AS component_n,
           COUNT(entry_offset_min)::integer AS component_entry_known_n,
           MAX(entry_offset_min) FILTER (WHERE component_name='eye') AS eye_entry_offset,
           MAX(entry_offset_min) FILTER (WHERE component_name='verbal') AS verbal_entry_offset,
           MAX(entry_offset_min) FILTER (WHERE component_name='motor') AS motor_entry_offset,
           MAX(nursingchartid) FILTER (WHERE component_name='verbal') AS verbal_chart_id
    FROM gcs_component_latest
    GROUP BY variant_cutoff,patientunitstayid,offset_min
)
SELECT g.variant_cutoff,g.patientunitstayid,g.offset_min,
       g.gcs_total,g.entry_offset_min,g.nursingchartid,g.source_priority,
       CASE g.source_priority WHEN 1 THEN 'recorded_total' WHEN 2 THEN 'component_sum' END AS gcs_source,
       r.gcs_total AS recorded_total_at_offset,
       x.gcs_total AS component_sum_at_offset,
       e.gcs_eye,e.gcs_verbal,e.gcs_motor,
       d.eye_entry_offset,d.verbal_entry_offset,d.motor_entry_offset,
       COALESCE(d.component_n,0)::integer AS numeric_component_n,
       COALESCE(d.component_entry_known_n,0)::integer AS component_entry_known_n,
       v.raw_value AS selected_numeric_verbal_raw_value,
       v.label AS selected_numeric_verbal_label,
       v.name AS selected_numeric_verbal_name,
       CASE WHEN g.source_priority=1 THEN (g.entry_offset_min IS NOT NULL)::integer
            WHEN g.source_priority=2 THEN (COALESCE(d.component_entry_known_n,0)=3)::integer
       END AS all_used_entries_known,
       CASE WHEN r.gcs_total IS NOT NULL AND x.gcs_total IS NOT NULL
            THEN (r.gcs_total<>x.gcs_total)::integer END AS recorded_vs_sum_disagreement
FROM gcs_at_offset g
LEFT JOIN gcs_total_recorded r USING (variant_cutoff,patientunitstayid,offset_min)
LEFT JOIN gcs_component_total x USING (variant_cutoff,patientunitstayid,offset_min)
LEFT JOIN gcs_components_at_offset e USING (variant_cutoff,patientunitstayid,offset_min)
LEFT JOIN component_entries d USING (variant_cutoff,patientunitstayid,offset_min)
LEFT JOIN tmp_eicu_d_nurse v ON v.patientunitstayid=g.patientunitstayid
                             AND v.offset_min=g.offset_min
                             AND v.nursingchartid=d.verbal_chart_id;
CREATE UNIQUE INDEX tmp_eicu_d_gcs_offsets_idx
 ON tmp_eicu_d_gcs_offsets(variant_cutoff,patientunitstayid,offset_min);
ANALYZE tmp_eicu_d_gcs_offsets;

-- STEP 8. Select latest original GCS and latest entry-restricted proxy per cutoff.
CREATE TEMP TABLE tmp_eicu_d_targets ON COMMIT PRESERVE ROWS AS
SELECT c.patientunitstayid,k.cutoff_min,
       g.gcs_total AS gcs_last,g.offset_min AS gcs_offset_min,
       (k.cutoff_min-g.offset_min)/60.0 AS gcs_age_hours,
       g.entry_offset_min AS selected_entry_offset_min,
       g.gcs_source,g.recorded_total_at_offset,g.component_sum_at_offset,
       g.gcs_eye AS gcs_eye_at_offset,g.gcs_verbal AS gcs_verbal_at_offset,
       g.gcs_motor AS gcs_motor_at_offset,
       CASE WHEN g.source_priority=2 THEN g.gcs_eye END AS gcs_eye_used_in_sum,
       CASE WHEN g.source_priority=2 THEN g.gcs_verbal END AS gcs_verbal_used_in_sum,
       CASE WHEN g.source_priority=2 THEN g.gcs_motor END AS gcs_motor_used_in_sum,
       g.numeric_component_n,g.component_entry_known_n,
       g.eye_entry_offset,g.verbal_entry_offset,g.motor_entry_offset,
       g.selected_numeric_verbal_raw_value,g.selected_numeric_verbal_label,g.selected_numeric_verbal_name,
       CASE WHEN g.gcs_verbal IS NOT NULL THEN (g.gcs_verbal=1)::integer END AS verbal_at_offset_is1,
       CASE WHEN g.source_priority=2 THEN (g.gcs_verbal=1)::integer END AS verbal_used_in_sum_is1,
       g.recorded_vs_sum_disagreement,g.all_used_entries_known,
       CASE WHEN g.gcs_total IS NOT NULL THEN (g.entry_offset_min>k.cutoff_min)::integer END AS selected_known_entry_after_cutoff,
       CASE WHEN g.gcs_total IS NOT NULL THEN (g.all_used_entries_known=0)::integer END AS selected_entry_information_incomplete,
       q.gcs_total AS entryrestricted_gcs_last,q.offset_min AS entryrestricted_gcs_offset_min,
       q.gcs_source AS entryrestricted_gcs_source,
       (g.gcs_total IS DISTINCT FROM q.gcs_total)::integer AS entryrestricted_value_difference,
       (g.offset_min IS DISTINCT FROM q.offset_min)::integer AS entryrestricted_time_difference,
       CASE WHEN g.gcs_total IS NULL THEN 'missing'
            WHEN q.gcs_total IS NULL THEN 'observed_to_missing'
            WHEN g.gcs_total<>q.gcs_total THEN 'changed_value'
            WHEN g.offset_min<>q.offset_min THEN 'same_value_different_time'
            ELSE 'same_value_same_time' END AS entryrestricted_comparison
FROM tmp_eicu_l24_cohort c
CROSS JOIN (VALUES (720),(1440)) k(cutoff_min)
LEFT JOIN LATERAL (
    SELECT * FROM tmp_eicu_d_gcs_offsets g
    WHERE g.variant_cutoff=0 AND g.patientunitstayid=c.patientunitstayid
      AND g.offset_min BETWEEN 0 AND k.cutoff_min
    ORDER BY g.offset_min DESC,g.entry_offset_min DESC NULLS LAST,
             g.nursingchartid DESC NULLS LAST,g.source_priority ASC LIMIT 1
) g ON TRUE
LEFT JOIN LATERAL (
    SELECT * FROM tmp_eicu_d_gcs_offsets q
    WHERE q.variant_cutoff=k.cutoff_min AND q.patientunitstayid=c.patientunitstayid
      AND q.offset_min BETWEEN 0 AND k.cutoff_min
    ORDER BY q.offset_min DESC,q.entry_offset_min DESC NULLS LAST,
             q.nursingchartid DESC NULLS LAST,q.source_priority ASC LIMIT 1
) q ON TRUE;
CREATE UNIQUE INDEX tmp_eicu_d_targets_idx ON tmp_eicu_d_targets(patientunitstayid,cutoff_min);
ANALYZE tmp_eicu_d_targets;

-- Extra 6h target for exact replication of the original EICU-02 support variable.
CREATE TEMP TABLE tmp_eicu_e_targets ON COMMIT PRESERVE ROWS AS
SELECT patientunitstayid, cutoff_min, gcs_offset_min, gcs_last, gcs_source,
       selected_entry_offset_min, entryrestricted_gcs_last, entryrestricted_gcs_offset_min
FROM tmp_eicu_d_targets
UNION ALL
SELECT patientunitstayid, 360, NULL::integer, NULL::integer, NULL::text,
       NULL::integer, NULL::integer, NULL::integer
FROM tmp_eicu_l24_cohort;
CREATE UNIQUE INDEX tmp_eicu_e_targets_idx ON tmp_eicu_e_targets(patientunitstayid,cutoff_min);
ANALYZE tmp_eicu_e_targets;

-- STEP 10. Original respiratory evidence mappings (EICU-02), unchanged.
-- Materialize once; reuse for cutoff and GCS-time support proxies.
-- ============================================================================
CREATE TEMP TABLE tmp_eicu_d_resp_states ON COMMIT PRESERVE ROWS AS
WITH eligible_stays AS (SELECT patientunitstayid,max_offset_min FROM tmp_eicu_e_v2_scope),
respchart_events AS MATERIALIZED (
    SELECT
        rc.patientunitstayid,
        COALESCE(
            rc.respchartoffset,
            rc.respchartentryoffset
        )::integer AS offset_min,
        LOWER(
            TRIM(COALESCE(rc.respchartvaluelabel, ''))
        ) AS label,
        LOWER(
            TRIM(COALESCE(rc.respchartvalue, ''))
        ) AS value
    FROM eicu_crd.respiratorycharting AS rc
    INNER JOIN eligible_stays AS es
        ON es.patientunitstayid = rc.patientunitstayid
    WHERE COALESCE(
              rc.respchartoffset,
              rc.respchartentryoffset
          ) BETWEEN 0 AND es.max_offset_min
),

-- ============================================================================
-- Classify explicit respiratory-support evidence.
--
-- is_active_imv:
--   Explicit invasive ventilator device, active ventilator status, or invasive
--   ventilator mode. Explicit NIV terms are excluded.
--
-- is_active_niv:
--   Explicit NIV/BiPAP/AVAPS/non-invasive CPAP device evidence.
--
-- is_explicit_not_imv:
--   Explicit ventilator stop/extubation or a clearly non-invasive/non-ventilator
--   oxygen-delivery device. This is used to override earlier IMV evidence.
-- ============================================================================
respchart_classified AS (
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
                        AND value IN (
                            'ventilator',
                            'mechanical ventilator'
                        )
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
        END AS is_active_imv,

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
                        AND value ~
                            '(^|[^a-z])cpap([^a-z]|$)'
                    )
                )
            THEN 1
            ELSE 0
        END AS is_active_niv,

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
        END AS is_explicit_not_imv

    FROM respchart_events
),

-- ============================================================================
-- Collapse multiple rows at the same offset into one respiratory-support state.
-- IMV receives priority only when explicit IMV evidence exists at that same
-- offset. The overlap flag is retained for QC.
-- ============================================================================
resp_state_at_offset AS (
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
    FROM respchart_classified
    GROUP BY
        patientunitstayid,
        offset_min
    HAVING
           MAX(is_active_imv) = 1
        OR MAX(is_active_niv) = 1
        OR MAX(is_explicit_not_imv) = 1
)
SELECT * FROM resp_state_at_offset;
CREATE UNIQUE INDEX tmp_eicu_d_resp_states_idx ON tmp_eicu_d_resp_states(patientunitstayid,offset_min);
ANALYZE tmp_eicu_d_resp_states;

CREATE TEMP TABLE tmp_eicu_d_vent_intervals ON COMMIT PRESERVE ROWS AS
WITH eligible_stays AS (SELECT patientunitstayid FROM tmp_eicu_l24_cohort),
respiratorycare_intervals AS MATERIALIZED (
    SELECT
        rc.patientunitstayid,
        rc.ventstartoffset::integer AS start_offset_min,
        NULLIF(rc.ventendoffset, 0)::integer AS end_offset_min,
        'current_vent_interval'::text AS interval_source
    FROM eicu_crd.respiratorycare AS rc
    INNER JOIN eligible_stays AS es
        ON es.patientunitstayid = rc.patientunitstayid
    WHERE rc.ventstartoffset IS NOT NULL

    UNION ALL

    SELECT
        rc.patientunitstayid,
        rc.priorventstartoffset::integer AS start_offset_min,
        NULLIF(rc.priorventendoffset, 0)::integer AS end_offset_min,
        'prior_vent_interval'::text AS interval_source
    FROM eicu_crd.respiratorycare AS rc
    INNER JOIN eligible_stays AS es
        ON es.patientunitstayid = rc.patientunitstayid
    WHERE rc.priorventstartoffset IS NOT NULL
),

valid_respiratorycare_intervals AS (
    SELECT
        patientunitstayid,
        start_offset_min,
        end_offset_min,
        interval_source
    FROM respiratorycare_intervals
    WHERE
        (
            end_offset_min IS NULL
            OR end_offset_min >= start_offset_min
        )
      AND start_offset_min <= 1440
)
SELECT * FROM valid_respiratorycare_intervals;
CREATE INDEX tmp_eicu_d_vent_intervals_idx ON tmp_eicu_d_vent_intervals(patientunitstayid,start_offset_min);
ANALYZE tmp_eicu_d_vent_intervals;

CREATE TEMP TABLE tmp_eicu_d_airway ON COMMIT PRESERVE ROWS AS
WITH eligible_stays AS (SELECT patientunitstayid FROM tmp_eicu_l24_cohort),
invasive_airway_events AS MATERIALIZED (
    SELECT
        rc.patientunitstayid,
        COALESCE(
            rc.respcarestatusoffset,
            rc.ventstartoffset
        )::integer AS offset_min,
        LOWER(TRIM(COALESCE(rc.airwaytype, ''))) AS airwaytype
    FROM eicu_crd.respiratorycare AS rc
    INNER JOIN eligible_stays AS es
        ON es.patientunitstayid = rc.patientunitstayid
    WHERE COALESCE(
              rc.respcarestatusoffset,
              rc.ventstartoffset
          ) BETWEEN 0 AND 1440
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
          )
)
SELECT * FROM invasive_airway_events;
CREATE INDEX tmp_eicu_d_airway_idx ON tmp_eicu_d_airway(patientunitstayid,offset_min);
ANALYZE tmp_eicu_d_airway;

-- STEP 11. Apply the original 4-hour IMV hierarchy at both model cutoffs and
-- each selected GCS observation time. No new definition of IMV is introduced.
CREATE TEMP TABLE tmp_eicu_d_support ON COMMIT PRESERVE ROWS AS
SELECT t.patientunitstayid,t.cutoff_min,k.context,k.target_offset_min,
       CASE WHEN k.target_offset_min IS NULL THEN NULL
            WHEN r.support_state IN ('NIV','NOT_IMV') THEN 0
            WHEN r.support_state='IMV' THEN 1
            WHEN iv.interval_n>0 THEN 1
            WHEN aw.airway_n>0 THEN 1 ELSE 0 END::integer AS imv_status,
       CASE WHEN k.target_offset_min IS NULL THEN NULL
            WHEN r.support_state IS NOT NULL THEN 'latest_respchart_state'
            WHEN iv.interval_n>0 THEN 'respiratorycare_interval'
            WHEN aw.airway_n>0 THEN 'recent_invasive_airway'
            ELSE 'no_active_imv_evidence' END AS imv_source,
       r.support_state AS latest_support_state,
       r.offset_min AS latest_support_offset_min,
       r.has_imv_evidence,r.has_niv_evidence,r.has_not_imv_evidence,
       CASE WHEN r.support_state IS NOT NULL THEN (r.has_imv_evidence=1 AND r.has_niv_evidence=1)::integer END AS same_offset_imv_niv_overlap,
       CASE WHEN k.target_offset_min IS NOT NULL THEN iv.interval_n END AS matching_vent_interval_n,
       CASE WHEN k.target_offset_min IS NOT NULL THEN iv.closed_interval_n END AS matching_closed_vent_interval_n,
       CASE WHEN k.target_offset_min IS NOT NULL THEN iv.open_interval_n END AS matching_open_vent_interval_n,
       CASE WHEN k.target_offset_min IS NOT NULL THEN aw.airway_n END AS recent_invasive_airway_n,
       aw.latest_airway_offset,aw.recent_airway_types,
       CASE WHEN k.target_offset_min IS NULL THEN NULL
            WHEN r.support_state IS NULL AND iv.interval_n=0 AND aw.airway_n=0 THEN 1
            ELSE 0 END::integer AS no_direct_imv_status_evidence
FROM tmp_eicu_e_targets t
CROSS JOIN LATERAL (VALUES ('cutoff',t.cutoff_min),('gcs_time',t.gcs_offset_min)) k(context,target_offset_min)
LEFT JOIN LATERAL (
    SELECT * FROM tmp_eicu_d_resp_states r
    WHERE r.patientunitstayid=t.patientunitstayid
      AND r.offset_min BETWEEN k.target_offset_min-240 AND k.target_offset_min
    ORDER BY r.offset_min DESC LIMIT 1
) r ON TRUE
LEFT JOIN LATERAL (
    SELECT COUNT(*)::integer AS interval_n,
           COUNT(*) FILTER (WHERE i.end_offset_min IS NOT NULL)::integer AS closed_interval_n,
           COUNT(*) FILTER (WHERE i.end_offset_min IS NULL)::integer AS open_interval_n
    FROM tmp_eicu_d_vent_intervals i
    WHERE i.patientunitstayid=t.patientunitstayid
      AND ((i.start_offset_min<=k.target_offset_min AND i.end_offset_min IS NOT NULL
             AND i.end_offset_min>=k.target_offset_min)
           OR (i.start_offset_min BETWEEN k.target_offset_min-240 AND k.target_offset_min
             AND i.end_offset_min IS NULL))
) iv ON TRUE
LEFT JOIN LATERAL (
    SELECT COUNT(*)::integer AS airway_n,MAX(a.offset_min) AS latest_airway_offset,
           STRING_AGG(DISTINCT a.airwaytype, ' | ' ORDER BY a.airwaytype) AS recent_airway_types
    FROM tmp_eicu_d_airway a
    WHERE a.patientunitstayid=t.patientunitstayid
      AND a.offset_min BETWEEN k.target_offset_min-240 AND k.target_offset_min
) aw ON TRUE;
CREATE UNIQUE INDEX tmp_eicu_d_support_idx ON tmp_eicu_d_support(patientunitstayid,cutoff_min,context);
ANALYZE tmp_eicu_d_support;


-- STEP 12. Raw respiratory chart source audit. Broad Table 1 NIV rule exactly
-- reproduces EICU-02; do not confuse an NIV-related label with active therapy.
CREATE TEMP TABLE tmp_eicu_e_resp_raw ON COMMIT PRESERVE ROWS AS
WITH r AS (
    SELECT rc.patientunitstayid,rc.respchartid,
           COALESCE(rc.respchartoffset,rc.respchartentryoffset)::integer AS offset_min,
           rc.respchartoffset AS observed_offset_min,rc.respchartentryoffset AS entry_offset_min,
           LOWER(TRIM(COALESCE(rc.respchartvaluelabel,''))) AS label,
           LOWER(TRIM(COALESCE(rc.respchartvalue,''))) AS value
    FROM eicu_crd.respiratorycharting rc
    JOIN tmp_eicu_e_v2_scope c USING(patientunitstayid)
    WHERE COALESCE(rc.respchartoffset,rc.respchartentryoffset) BETWEEN 0 AND c.max_offset_min
), flags AS (
    SELECT r.*,
           ((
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
        )) AS original_niv,
           (value ~ '(^|[^a-z])(off|none|no|stop|stopped|discontinued|room air|not in use)([^a-z]|$)'
              OR value LIKE '%not using%' OR value LIKE '%turned off%' OR value LIKE '%discontinue%'
              OR value LIKE '%extubat%' OR value='') AS inactive_or_empty,
           (label ~ '(^|[^a-z])cpap([^a-z]|$)' OR value ~ '(^|[^a-z])cpap([^a-z]|$)' OR value LIKE '%s/t%') AS cpap_st_related,
           (label ~ '(non-invasive|non invasive|bipap|bi-pap|avaps)' OR value ~ '(non-invasive|non invasive|bipap|bi-pap|avaps)') AS explicit_noninvasive_terms,
           (label ~ '(^|[^a-z])niv([^a-z]|$)' OR value ~ '(^|[^a-z])niv([^a-z]|$)') AS niv_token_candidate,
           ((label LIKE '%device%' OR label LIKE '%delivery%' OR label LIKE '%mask%') AND value ~ '(bipap|bi-pap|cpap|non-invasive|non invasive|(^|[^a-z])niv([^a-z]|$))') AS device_candidate
    FROM r
)
SELECT f.*, (original_niv AND NOT inactive_or_empty AND cpap_st_related AND NOT explicit_noninvasive_terms) AS ambiguous_cpap_st,
       (original_niv AND NOT inactive_or_empty AND (explicit_noninvasive_terms OR device_candidate)) AS active_explicit_niv_candidate
FROM flags f;
CREATE INDEX tmp_eicu_e_resp_raw_idx ON tmp_eicu_e_resp_raw(patientunitstayid,offset_min);
ANALYZE tmp_eicu_e_resp_raw;

-- Independent structured treatment documentation. Candidate evidence only;
-- treatmentOffset is entry time, not actual start or stop of therapy.
CREATE TEMP TABLE tmp_eicu_e_treatment ON COMMIT PRESERVE ROWS AS
SELECT t.patientunitstayid,t.treatmentoffset AS offset_min,t.treatmentstring,
       (LOWER(COALESCE(t.treatmentstring,'')) ~ '(non[- ]?invasive (positive pressure |mechanical )?ventilat|bipap|bi-pap|(^|[^a-z])nippv([^a-z]|$)|(^|[^a-z])niv([^a-z]|$))') AS niv_candidate,
       (LOWER(COALESCE(t.treatmentstring,'')) ~ '(invasive mechanical ventilation|endotracheal intubat|(^|[^a-z])intubation([^a-z]|$))'
          AND LOWER(COALESCE(t.treatmentstring,'')) !~ '(non[- ]?invasive|reintubation risk)') AS imv_candidate
FROM eicu_crd.treatment t JOIN tmp_eicu_e_v2_scope c USING(patientunitstayid)
WHERE t.treatmentoffset BETWEEN 0 AND c.max_offset_min;
CREATE INDEX tmp_eicu_e_treatment_idx ON tmp_eicu_e_treatment(patientunitstayid,offset_min);
ANALYZE tmp_eicu_e_treatment;

-- Respiratorycare provenance: interval rows with their documentation offset.
-- Preserve original D interval definition, add audit-only source timestamp.
CREATE TEMP TABLE tmp_eicu_e_interval_record ON COMMIT PRESERVE ROWS AS
SELECT rc.patientunitstayid,rc.respcareid,rc.respcarestatusoffset AS record_offset_min,
       z.start_offset_min,z.end_offset_min,z.interval_source,
       LOWER(TRIM(COALESCE(rc.airwaytype,''))) AS same_row_airwaytype
FROM eicu_crd.respiratorycare rc JOIN tmp_eicu_l24_cohort c USING(patientunitstayid)
CROSS JOIN LATERAL (VALUES
  (rc.ventstartoffset,NULLIF(rc.ventendoffset,0),'current_vent_interval'),
  (rc.priorventstartoffset,NULLIF(rc.priorventendoffset,0),'prior_vent_interval')
) z(start_offset_min,end_offset_min,interval_source)
WHERE z.start_offset_min IS NOT NULL AND z.start_offset_min<=1440
  AND (z.end_offset_min IS NULL OR z.end_offset_min>=z.start_offset_min);
CREATE INDEX tmp_eicu_e_interval_record_idx ON tmp_eicu_e_interval_record(patientunitstayid,start_offset_min);
ANALYZE tmp_eicu_e_interval_record;

-- STEP 13. Medication orders and infusion flowsheet evidence. Exact original
-- vasopressor predicates and 0-6h overlap semantics retained (including
-- cancellation/zero-rate records, which are separately audited). drugnameid
-- is a local extension; read it if present, without a local dictionary join.
-- Additional name aliases and agent classification are QC-only.
CREATE TEMP TABLE tmp_eicu_e_med ON COMMIT PRESERVE ROWS AS
WITH x AS (
 SELECT m.patientunitstayid,m.medicationid,m.drugstartoffset AS start_offset_min,
        NULLIF(m.drugstopoffset,0) AS stop_offset_min,m.drugorderoffset AS order_offset_min,
        LOWER(TRIM(COALESCE(m.drugname,''))) AS drugname,
        to_jsonb(m)->>'drugnameid' AS local_drugnameid,
        LOWER(TRIM(COALESCE(m.drugordercancelled,''))) AS cancelled,
        LOWER(TRIM(COALESCE(m.routeadmin,''))) AS route,
        LOWER(TRIM(COALESCE(m.frequency,''))) AS frequency,
        COALESCE(((
            (CASE WHEN (to_jsonb(m)->>'drugnameid') ~ '^[0-9]{1,9}$' THEN (to_jsonb(m)->>'drugnameid')::integer END) IN (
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
      AND LOWER(COALESCE(m.drugname, '')) NOT LIKE '%milrinone%'),FALSE) AS original_vasopressor
 FROM eicu_crd.medication m JOIN tmp_eicu_e_v2_scope c USING(patientunitstayid)
 WHERE m.drugstartoffset IS NOT NULL AND m.drugstartoffset<=c.max_offset_min
), a AS (
 SELECT x.*, CASE
        WHEN drugname ~ '(^|[^a-z])(norepinephrine|noradrenaline|levophed)([^a-z]|$)' THEN 'norepinephrine'
        WHEN drugname ~ '(^|[^a-z])(epinephrine|adrenaline)([^a-z]|$)' THEN 'epinephrine'
        WHEN drugname ~ '(^|[^a-z])(phenylephrine|neosynephrine|neo-synephrine)([^a-z]|$)' THEN 'phenylephrine'
        WHEN drugname ~ '(^|[^a-z])vasopressin([^a-z]|$)' THEN 'vasopressin'
        WHEN drugname ~ '(^|[^a-z])dopamine([^a-z]|$)' THEN 'dopamine'
        WHEN drugname ~ '(^|[^a-z])(propofol|diprivan)([^a-z]|$)' THEN 'propofol'
        WHEN drugname ~ '(^|[^a-z])(dexmedetomidine|precedex)([^a-z]|$)' THEN 'dexmedetomidine'
        WHEN drugname ~ '(^|[^a-z])(midazolam|versed)([^a-z]|$)' THEN 'midazolam'
        WHEN drugname ~ '(^|[^a-z])(fentanyl|sublimaze)([^a-z]|$)' THEN 'fentanyl'
        ELSE NULL END AS agent FROM x
)
SELECT a.*,(cancelled='no' AND (stop_offset_min IS NULL OR stop_offset_min>=start_offset_min)) AS valid_noncancelled_order,
       (route LIKE '%continuous%' OR frequency LIKE '%continuous%' OR frequency LIKE '%titration%') AS continuous_order_label
FROM a;
CREATE INDEX tmp_eicu_e_med_idx ON tmp_eicu_e_med(patientunitstayid,start_offset_min);
ANALYZE tmp_eicu_e_med;

CREATE TEMP TABLE tmp_eicu_e_infusion ON COMMIT PRESERVE ROWS AS
WITH x AS (
 SELECT id.patientunitstayid,id.infusiondrugid,id.infusionoffset AS offset_min,
        LOWER(TRIM(COALESCE(id.drugname,''))) AS drugname,
        id.drugrate AS drugrate_raw,id.infusionrate AS infusionrate_raw,
        CASE WHEN TRIM(COALESCE(id.drugrate,'')) ~ '^[+-]?([0-9]+([.][0-9]*)?|[.][0-9]+)([eE][+-]?[0-9]{1,3})?$' THEN TRIM(id.drugrate)::numeric END AS drugrate_numeric,
        CASE WHEN TRIM(COALESCE(id.infusionrate,'')) ~ '^[+-]?([0-9]+([.][0-9]*)?|[.][0-9]+)([eE][+-]?[0-9]{1,3})?$' THEN TRIM(id.infusionrate)::numeric END AS infusionrate_numeric,
        COALESCE(((
            LOWER(COALESCE(id.drugname, '')) LIKE '%norepinephrine%'
            OR LOWER(COALESCE(id.drugname, '')) LIKE '%levophed%'
            OR LOWER(COALESCE(id.drugname, '')) LIKE '%epinephrine%'
            OR LOWER(COALESCE(id.drugname, '')) LIKE '%vasopressin%'
            OR LOWER(COALESCE(id.drugname, '')) LIKE '%phenylephrine%'
            OR LOWER(COALESCE(id.drugname, '')) LIKE '%neosynephrine%'
            OR LOWER(COALESCE(id.drugname, '')) LIKE '%neo-synephrine%'
            OR LOWER(COALESCE(id.drugname, '')) LIKE '%dopamine%'
          )
      AND LOWER(COALESCE(id.drugname, '')) NOT LIKE '%dobutamine%'
      AND LOWER(COALESCE(id.drugname, '')) NOT LIKE '%milrinone%'),FALSE) AS original_vasopressor
 FROM eicu_crd.infusiondrug id JOIN tmp_eicu_e_v2_scope c USING(patientunitstayid)
 WHERE id.infusionoffset BETWEEN 0 AND c.max_offset_min
), a AS (
 SELECT x.*, CASE
        WHEN drugname ~ '(^|[^a-z])(norepinephrine|noradrenaline|levophed)([^a-z]|$)' THEN 'norepinephrine'
        WHEN drugname ~ '(^|[^a-z])(epinephrine|adrenaline)([^a-z]|$)' THEN 'epinephrine'
        WHEN drugname ~ '(^|[^a-z])(phenylephrine|neosynephrine|neo-synephrine)([^a-z]|$)' THEN 'phenylephrine'
        WHEN drugname ~ '(^|[^a-z])vasopressin([^a-z]|$)' THEN 'vasopressin'
        WHEN drugname ~ '(^|[^a-z])dopamine([^a-z]|$)' THEN 'dopamine'
        WHEN drugname ~ '(^|[^a-z])(propofol|diprivan)([^a-z]|$)' THEN 'propofol'
        WHEN drugname ~ '(^|[^a-z])(dexmedetomidine|precedex)([^a-z]|$)' THEN 'dexmedetomidine'
        WHEN drugname ~ '(^|[^a-z])(midazolam|versed)([^a-z]|$)' THEN 'midazolam'
        WHEN drugname ~ '(^|[^a-z])(fentanyl|sublimaze)([^a-z]|$)' THEN 'fentanyl'
        ELSE NULL END AS agent FROM x
), f AS (
 SELECT a.*,
   (COALESCE(drugrate_numeric<=0,FALSE) OR COALESCE(infusionrate_numeric<=0,FALSE)
       OR LOWER(TRIM(COALESCE(drugrate_raw,''))) IN ('off','stop','stopped','hold','held','discontinued')
       OR LOWER(TRIM(COALESCE(infusionrate_raw,''))) IN ('off','stop','stopped','hold','held','discontinued')) AS stop_or_zero_evidence,
   (COALESCE(drugrate_numeric>0,FALSE) OR COALESCE(infusionrate_numeric>0,FALSE)) AS positive_rate_evidence
 FROM a
)
SELECT f.*,
       (positive_rate_evidence AND NOT stop_or_zero_evidence) AS positive_rate_unconflicted,
       (COALESCE(drugrate_numeric>0,FALSE) AND NOT stop_or_zero_evidence) AS positive_drugrate_unconflicted,
       (drugrate_numeric IS NULL AND COALESCE(infusionrate_numeric>0,FALSE) AND NOT stop_or_zero_evidence) AS pump_only_positive
FROM f;
CREATE INDEX tmp_eicu_e_infusion_idx ON tmp_eicu_e_infusion(patientunitstayid,offset_min,agent);
ANALYZE tmp_eicu_e_infusion;

-- Same-agent same-offset consolidation for GCS-time recent-state proxy.
-- If both positive and stop/zero at an offset, retain conflict, no active proxy.
-- Unknown later rate records do not silently carry a preceding positive rate.
CREATE TEMP TABLE tmp_eicu_e_infusion_state ON COMMIT PRESERVE ROWS AS
SELECT patientunitstayid,agent,offset_min,
       BOOL_OR(positive_rate_unconflicted) AS any_positive,
       BOOL_OR(stop_or_zero_evidence) AS any_stop_or_zero,
       BOOL_OR(positive_rate_evidence) AND BOOL_OR(stop_or_zero_evidence) AS conflict_at_offset
FROM tmp_eicu_e_infusion
WHERE agent IS NOT NULL
GROUP BY patientunitstayid,agent,offset_min;
CREATE UNIQUE INDEX tmp_eicu_e_infusion_state_idx ON tmp_eicu_e_infusion_state(patientunitstayid,agent,offset_min);
ANALYZE tmp_eicu_e_infusion_state;

-- STEP 14. Lactate: same -6h to cutoff window as MIMIC-E. Primary exact
-- canonical 'lactate', mmol/L, positive finite value. Explicit unit conflicts
-- and unknown units are excluded from primary values, not guessed. Other
-- plausible labels retained as candidates; no unit conversion assumed.
-- Source revised offset audited separately (not a confirmed availability time).
CREATE TEMP TABLE tmp_eicu_e_lactate ON COMMIT PRESERVE ROWS AS
WITH x AS (
 SELECT l.patientunitstayid,l.labid,l.labresultoffset AS offset_min,
        l.labresultrevisedoffset AS revised_offset_min,l.labname,to_jsonb(l)->>'labnameid' AS local_labnameid,
        LOWER(TRIM(COALESCE(l.labname,''))) AS normalized_name,l.labresult::numeric AS lab_value,
        l.labmeasurenamesystem AS system_unit,l.labmeasurenameinterface AS interface_unit,
        LOWER(REGEXP_REPLACE(TRIM(COALESCE(l.labmeasurenamesystem,'')), '[[:space:]]+', '', 'g')) AS su,
        LOWER(REGEXP_REPLACE(TRIM(COALESCE(l.labmeasurenameinterface,'')), '[[:space:]]+', '', 'g')) AS iu
 FROM eicu_crd.lab l JOIN tmp_eicu_l24_cohort c USING(patientunitstayid)
 WHERE l.labresultoffset BETWEEN -360 AND 1440
   AND (LOWER(TRIM(COALESCE(l.labname,''))) LIKE '%lactate%'
         OR LOWER(TRIM(COALESCE(l.labname,''))) LIKE '%lactic acid%')
), f AS (
 SELECT x.*,(normalized_name='lactate') AS canonical_name,
        (su<>'' AND iu<>'' AND su<>iu AND NOT (su IN ('mmol/l','mmol/liter','mmol/litre') AND iu IN ('mmol/l','mmol/liter','mmol/litre'))) AS unit_conflict,
        (su IN ('mmol/l','mmol/liter','mmol/litre') AND iu IN ('','mmol/l','mmol/liter','mmol/litre')
          OR su='' AND iu IN ('mmol/l','mmol/liter','mmol/litre')) AS mmol_unit,
        (COALESCE(lab_value>0 AND lab_value::double precision<'Infinity'::double precision,FALSE)) AS positive_finite
 FROM x
)
SELECT f.*, (canonical_name AND mmol_unit AND positive_finite) AS valid_lactate
FROM f;
CREATE INDEX tmp_eicu_e_lactate_idx ON tmp_eicu_e_lactate(patientunitstayid,offset_min,revised_offset_min,labid);
ANALYZE tmp_eicu_e_lactate;

-- Entry-time restricted support audit: identical D chart classification with
-- known respiratory chart entry offset <= each cutoff. For interval fallback,
-- require respiratorycare source row documented by cutoff; for airway fallback,
-- use only airway observations with actual recorded status offset by cutoff.
-- Audit proxy only, not a clinical gold standard or proof of real-time access.
CREATE TEMP TABLE tmp_eicu_e_resp_states_known ON COMMIT PRESERVE ROWS AS
WITH eligible_stays AS (SELECT patientunitstayid FROM tmp_eicu_l24_cohort),
respchart_events AS MATERIALIZED (
    SELECT
        k.cutoff_min,
        rc.patientunitstayid,
        COALESCE(
            rc.respchartoffset,
            rc.respchartentryoffset
        )::integer AS offset_min,
        LOWER(
            TRIM(COALESCE(rc.respchartvaluelabel, ''))
        ) AS label,
        LOWER(
            TRIM(COALESCE(rc.respchartvalue, ''))
        ) AS value
    FROM eicu_crd.respiratorycharting AS rc
    INNER JOIN eligible_stays AS es
        ON es.patientunitstayid = rc.patientunitstayid
    CROSS JOIN (VALUES (360),(720),(1440)) k(cutoff_min)
    WHERE rc.respchartentryoffset IS NOT NULL
      AND rc.respchartentryoffset<=k.cutoff_min
      AND COALESCE(
              rc.respchartoffset,
              rc.respchartentryoffset
          ) BETWEEN 0 AND k.cutoff_min
),

-- ============================================================================
-- Classify explicit respiratory-support evidence.
--
-- is_active_imv:
--   Explicit invasive ventilator device, active ventilator status, or invasive
--   ventilator mode. Explicit NIV terms are excluded.
--
-- is_active_niv:
--   Explicit NIV/BiPAP/AVAPS/non-invasive CPAP device evidence.
--
-- is_explicit_not_imv:
--   Explicit ventilator stop/extubation or a clearly non-invasive/non-ventilator
--   oxygen-delivery device. This is used to override earlier IMV evidence.
-- ============================================================================
respchart_classified AS (
    SELECT
        cutoff_min,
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
                        AND value IN (
                            'ventilator',
                            'mechanical ventilator'
                        )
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
        END AS is_active_imv,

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
                        AND value ~
                            '(^|[^a-z])cpap([^a-z]|$)'
                    )
                )
            THEN 1
            ELSE 0
        END AS is_active_niv,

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
        END AS is_explicit_not_imv

    FROM respchart_events
),

-- ============================================================================
-- Collapse multiple rows at the same offset into one respiratory-support state.
-- IMV receives priority only when explicit IMV evidence exists at that same
-- offset. The overlap flag is retained for QC.
-- ============================================================================
resp_state_at_offset AS (
    SELECT
        cutoff_min,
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
    FROM respchart_classified
    GROUP BY
        cutoff_min,
        patientunitstayid,
        offset_min
    HAVING
           MAX(is_active_imv) = 1
        OR MAX(is_active_niv) = 1
        OR MAX(is_explicit_not_imv) = 1
)
SELECT * FROM resp_state_at_offset;
CREATE UNIQUE INDEX tmp_eicu_e_resp_states_known_idx ON tmp_eicu_e_resp_states_known(patientunitstayid,cutoff_min,offset_min);
ANALYZE tmp_eicu_e_resp_states_known;

CREATE TEMP TABLE tmp_eicu_e_airway_known ON COMMIT PRESERVE ROWS AS
SELECT rc.patientunitstayid,rc.respcarestatusoffset AS offset_min
FROM eicu_crd.respiratorycare rc JOIN tmp_eicu_l24_cohort c USING(patientunitstayid)
WHERE rc.respcarestatusoffset BETWEEN 0 AND 1440
  AND rc.airwaytype IS NOT NULL
  AND (LOWER(TRIM(rc.airwaytype)) IN ('oral ett','nasal ett','cricothyrotomy','double-lumen tube')
       OR LOWER(TRIM(rc.airwaytype)) LIKE '%endotracheal%'
       OR LOWER(TRIM(rc.airwaytype)) LIKE '%oral ett%'
       OR LOWER(TRIM(rc.airwaytype)) LIKE '%nasal ett%');
CREATE INDEX tmp_eicu_e_airway_known_idx ON tmp_eicu_e_airway_known(patientunitstayid,offset_min);
ANALYZE tmp_eicu_e_airway_known;

-- STEP 15. One row per stay and cutoff. Use lateral per-stay aggregation to
-- avoid multiplying source rows across respiratory, medication and lab tables.
CREATE TEMP TABLE tmp_eicu_e_long ON COMMIT PRESERVE ROWS AS
SELECT t.patientunitstayid,t.cutoff_min,
       t.gcs_last AS gcs_last,
       t.gcs_offset_min AS gcs_offset_min,
       t.gcs_source AS gcs_source,
       s.imv_status AS imv_status,
       s.imv_source AS imv_source,
       s.latest_support_state AS latest_support_state,
       s.latest_support_offset_min AS latest_support_offset_min,
       sg.imv_status AS imv_at_gcs,
       sg.imv_source AS imv_at_gcs_source,
       s.no_direct_imv_status_evidence AS imv_no_direct_evidence,
       s.matching_vent_interval_n AS imv_matching_interval_n,
       s.recent_invasive_airway_n AS imv_recent_airway_n,
       r.resp_record_n AS resp_record_n,
       r.niv_any AS niv_any,
       r.niv_record_n AS niv_record_n,
       r.niv_distinct_offset_n AS niv_distinct_offset_n,
       r.niv_first_offset AS niv_first_offset,
       r.niv_last_offset AS niv_last_offset,
       r.niv_inactive_or_empty_n AS niv_inactive_or_empty_n,
       r.niv_cpap_st_ambiguous_n AS niv_cpap_st_ambiguous_n,
       r.niv_explicit_candidate_any AS niv_explicit_candidate_any,
       r.niv_explicit_candidate_n AS niv_explicit_candidate_n,
       r.niv_token_not_original_n AS niv_token_not_original_n,
       r.niv_device_candidate_n AS niv_device_candidate_n,
       r.niv_entry_after_cutoff_n AS niv_entry_after_cutoff_n,
       r.niv_label_value_pairs AS niv_label_value_pairs,
       r.resp_rows_at_selected_offset_n AS resp_rows_at_selected_offset_n,
       r.resp_rows_at_selected_offset_entry_by_cutoff_n AS resp_rows_at_selected_offset_entry_by_cutoff_n,
       q.niv_state_evidence_any AS niv_state_evidence_any,
       q.niv_state_only_any AS niv_state_only_any,
       q.niv_state_only_n AS niv_state_only_n,
       q.niv_state_first_offset AS niv_state_first_offset,
       q.niv_state_last_offset AS niv_state_last_offset,
       q.niv_imv_same_offset_n AS niv_imv_same_offset_n,
       q.imv_chart_evidence_any AS imv_chart_evidence_any,
       q.imv_chart_first_offset AS imv_chart_first_offset,
       q.imv_chart_last_offset AS imv_chart_last_offset,
       q.imv_chart_offset_n AS imv_chart_offset_n,
       q.niv_then_imv_chart_sequence AS niv_then_imv_chart_sequence,
       q.first_niv_before_first_imv_chart AS first_niv_before_first_imv_chart,
       (COALESCE(s.latest_support_state='NIV',FALSE))::integer AS niv_recent_state_at_cutoff,
       tr.treatment_record_n AS treatment_record_n,
       tr.niv_treatment_candidate_any AS niv_treatment_candidate_any,
       tr.niv_treatment_candidate_paths AS niv_treatment_candidate_paths,
       tr.imv_treatment_candidate_any AS imv_treatment_candidate_any,
       iv.vent_interval_window_evidence_any AS vent_interval_window_evidence_any,
       iv.vent_interval_window_n AS vent_interval_window_n,
       iv.vent_interval_matching_cutoff_n AS vent_interval_matching_cutoff_n,
       iv.vent_interval_matching_entered_by_cutoff_n AS vent_interval_matching_entered_by_cutoff_n,
       iv.vent_interval_matching_entered_late_n AS vent_interval_matching_entered_late_n,
       iv.vent_interval_matching_entry_unknown_n AS vent_interval_matching_entry_unknown_n,
       iv.vent_interval_start_min AS vent_interval_start_min,
       aw.invasive_airway_any AS invasive_airway_any,
       aw.invasive_airway_n AS invasive_airway_n,
       aw.airway_types AS airway_types,
       (q.imv_chart_evidence_any=1 OR iv.vent_interval_window_evidence_any=1 OR aw.invasive_airway_any=1 OR s.imv_status=1)::integer AS imv_any_source_evidence,
       m.vasopressor_medication_any AS vasopressor_medication_any,
       m.vasopressor_medication_n AS vasopressor_medication_n,
       m.vasopressor_medication_noncancelled_any AS vasopressor_medication_noncancelled_any,
       m.vasopressor_medication_cancelled_n AS vasopressor_medication_cancelled_n,
       m.vasopressor_medication_unknown_cancel_n AS vasopressor_medication_unknown_cancel_n,
       m.vasopressor_medication_invalid_interval_n AS vasopressor_medication_invalid_interval_n,
       m.vasopressor_medication_order_late_n AS vasopressor_medication_order_late_n,
       m.vasopressor_medication_unmapped_name_n AS vasopressor_medication_unmapped_name_n,
       m.vasopressor_medication_names AS vasopressor_medication_names,
       m.sedative_order_any AS sedative_order_any,
       m.sedative_or_fentanyl_order_any AS sedative_or_fentanyl_order_any,
       m.sedative_or_fentanyl_continuous_order_any AS sedative_or_fentanyl_continuous_order_any,
       m.sedative_order_names AS sedative_order_names,
       f.vasopressor_infusion_any AS vasopressor_infusion_any,
       f.vasopressor_infusion_record_n AS vasopressor_infusion_record_n,
       f.vasopressor_positive_rate_any AS vasopressor_positive_rate_any,
       f.vasopressor_positive_drugrate_any AS vasopressor_positive_drugrate_any,
       f.vasopressor_pump_only_positive_n AS vasopressor_pump_only_positive_n,
       f.vasopressor_stop_or_zero_n AS vasopressor_stop_or_zero_n,
       f.vasopressor_unknown_rate_n AS vasopressor_unknown_rate_n,
       f.vasopressor_positive_stop_conflict_n AS vasopressor_positive_stop_conflict_n,
       f.vasopressor_name_positive_any AS vasopressor_name_positive_any,
       f.vasopressor_infusion_names AS vasopressor_infusion_names,
       f.sedative_infusion_record_any AS sedative_infusion_record_any,
       f.sedative_positive_rate_any AS sedative_positive_rate_any,
       f.sedative_or_fentanyl_infusion_record_any AS sedative_or_fentanyl_infusion_record_any,
       f.sedative_or_fentanyl_positive_rate_any AS sedative_or_fentanyl_positive_rate_any,
       f.sedative_or_fentanyl_positive_drugrate_any AS sedative_or_fentanyl_positive_drugrate_any,
       f.sedative_or_fentanyl_pump_only_positive_n AS sedative_or_fentanyl_pump_only_positive_n,
       f.sedative_or_fentanyl_unknown_rate_n AS sedative_or_fentanyl_unknown_rate_n,
       f.sedative_or_fentanyl_stop_or_zero_n AS sedative_or_fentanyl_stop_or_zero_n,
       f.sedative_infusion_names AS sedative_infusion_names,
       f.norepinephrine_positive_rate_any AS norepinephrine_positive_rate_any,
       f.epinephrine_positive_rate_any AS epinephrine_positive_rate_any,
       f.phenylephrine_positive_rate_any AS phenylephrine_positive_rate_any,
       f.vasopressin_positive_rate_any AS vasopressin_positive_rate_any,
       f.dopamine_positive_rate_any AS dopamine_positive_rate_any,
       f.propofol_positive_rate_any AS propofol_positive_rate_any,
       f.dexmedetomidine_positive_rate_any AS dexmedetomidine_positive_rate_any,
       f.midazolam_positive_rate_any AS midazolam_positive_rate_any,
       f.fentanyl_positive_rate_any AS fentanyl_positive_rate_any,
       (m.vasopressor_medication_any=1 OR f.vasopressor_infusion_any=1)::integer AS vasopressor_any,
       (m.vasopressor_medication_noncancelled_any=1 OR f.vasopressor_positive_rate_any=1)::integer AS vasopressor_stricter_documented_any,
       CASE WHEN t.gcs_offset_min IS NOT NULL THEN g.gcs_sed_positive_exact END AS gcs_sed_positive_exact,
       CASE WHEN t.gcs_offset_min IS NOT NULL THEN g.gcs_sed_or_fent_positive_exact END AS gcs_sed_or_fent_positive_exact,
       CASE WHEN t.gcs_offset_min IS NOT NULL THEN g.gcs_sed_positive_prior2h END AS gcs_sed_positive_prior2h,
       CASE WHEN t.gcs_offset_min IS NOT NULL THEN g.gcs_sed_or_fent_positive_prior2h END AS gcs_sed_or_fent_positive_prior2h,
       CASE WHEN t.gcs_offset_min IS NOT NULL THEN g.gcs_sed_or_fent_any_record_prior2h END AS gcs_sed_or_fent_any_record_prior2h,
       CASE WHEN t.gcs_offset_min IS NOT NULL THEN g.gcs_sed_or_fent_conflict_prior2h_n END AS gcs_sed_or_fent_conflict_prior2h_n,
       CASE WHEN t.gcs_offset_min IS NOT NULL THEN gl.gcs_sed_latest2h_positive_proxy END AS gcs_sed_latest2h_positive_proxy,
       CASE WHEN t.gcs_offset_min IS NOT NULL THEN gl.gcs_sed_or_fent_latest2h_positive_proxy END AS gcs_sed_or_fent_latest2h_positive_proxy,
       CASE WHEN t.gcs_offset_min IS NOT NULL THEN gl.gcs_sed_or_fent_latest2h_no_positive_n END AS gcs_sed_or_fent_latest2h_no_positive_n,
       CASE WHEN t.gcs_offset_min IS NOT NULL THEN gl.gcs_sed_or_fent_latest2h_agents END AS gcs_sed_or_fent_latest2h_agents,
       CASE WHEN t.gcs_offset_min IS NOT NULL THEN gm.gcs_sed_or_fent_order_prior2h END AS gcs_sed_or_fent_order_prior2h,
       CASE WHEN t.gcs_offset_min IS NOT NULL THEN gm.gcs_sed_or_fent_order_known_overlap_at_gcs END AS gcs_sed_or_fent_order_known_overlap_at_gcs,
       l.lactate_candidate_raw_n AS lactate_candidate_raw_n,
       l.lactate_canonical_raw_n AS lactate_canonical_raw_n,
       l.lactate_valid_row_n AS lactate_valid_row_n,
       l.lactate_canonical_unknown_or_conflict_unit_n AS lactate_canonical_unknown_or_conflict_unit_n,
       l.lactate_canonical_unit_conflict_n AS lactate_canonical_unit_conflict_n,
       l.lactate_canonical_both_unit_empty_n AS lactate_canonical_both_unit_empty_n,
       l.lactate_canonical_nonpositive_or_invalid_n AS lactate_canonical_nonpositive_or_invalid_n,
       l.lactate_gt30_n AS lactate_gt30_n,
       l.lactate_valid_revised_after_cutoff_n AS lactate_valid_revised_after_cutoff_n,
       l.lactate_valid_missing_revised_offset_n AS lactate_valid_missing_revised_offset_n,
       l.lactate_candidate_names_units AS lactate_candidate_names_units,
       ll.lactate_valid_n AS lactate_valid_n,
       ll.lactate_available AS lactate_available,
       ll.lactate_max AS lactate_max,
       ll.lactate_last_offset AS lactate_last_offset,
       ll.lactate_last AS lactate_last,
       ll.lactate_last_revised_offset AS lactate_last_revised_offset,
       lr.lactate_revised_by_cutoff_available AS lactate_revised_by_cutoff_available,
       lr.lactate_revised_by_cutoff_last AS lactate_revised_by_cutoff_last,
       m.medication_source_overlap_n,
       f.infusion_source_record_n,
       f.vasopressor_positive_rate_including_conflicts_any,
       f.sedative_or_fentanyl_positive_including_conflicts_any,
       l.lactate_canonical_positive_raw_n,
       l.lactate_canonical_positive_raw_max_unvalidated_unit,
       l.lactate_canonical_positive_raw_last_unvalidated_unit,
       l.lactate_candidate_local_ids,
       krs.support_state AS entryrestricted_latest_support_state,
       krs.offset_min AS entryrestricted_latest_support_offset_min,
       CASE WHEN krs.support_state IN ('NIV','NOT_IMV') THEN 0
            WHEN krs.support_state='IMV' THEN 1
            WHEN iv.vent_interval_matching_entered_by_cutoff_n>0 THEN 1
            WHEN kaw.known_airway_n>0 THEN 1 ELSE 0 END::integer AS imv_entryrestricted_status_proxy,
       CASE WHEN krs.support_state IS NOT NULL THEN 'latest_respchart_state'
            WHEN iv.vent_interval_matching_entered_by_cutoff_n>0 THEN 'respiratorycare_interval'
            WHEN kaw.known_airway_n>0 THEN 'recent_invasive_airway'
            ELSE 'no_active_imv_evidence' END AS imv_entryrestricted_source,
       kaw.known_airway_n AS entryrestricted_recent_airway_n
FROM tmp_eicu_e_targets t
JOIN tmp_eicu_d_support s ON s.patientunitstayid=t.patientunitstayid AND s.cutoff_min=t.cutoff_min AND s.context='cutoff'
JOIN tmp_eicu_d_support sg ON sg.patientunitstayid=t.patientunitstayid AND sg.cutoff_min=t.cutoff_min AND sg.context='gcs_time'
LEFT JOIN LATERAL (
 SELECT
    COUNT(*)::integer AS resp_record_n,
    (COUNT(*) FILTER (WHERE r.original_niv)::integer>0)::integer AS niv_any,
    COUNT(*) FILTER (WHERE r.original_niv)::integer AS niv_record_n,
    COUNT(DISTINCT r.offset_min) FILTER (WHERE r.original_niv)::integer AS niv_distinct_offset_n,
    MIN(r.offset_min) FILTER (WHERE r.original_niv) AS niv_first_offset,
    MAX(r.offset_min) FILTER (WHERE r.original_niv) AS niv_last_offset,
    COUNT(*) FILTER (WHERE r.original_niv AND r.inactive_or_empty)::integer AS niv_inactive_or_empty_n,
    COUNT(*) FILTER (WHERE r.ambiguous_cpap_st)::integer AS niv_cpap_st_ambiguous_n,
    (COUNT(*) FILTER (WHERE r.active_explicit_niv_candidate)::integer>0)::integer AS niv_explicit_candidate_any,
    COUNT(*) FILTER (WHERE r.active_explicit_niv_candidate)::integer AS niv_explicit_candidate_n,
    COUNT(*) FILTER (WHERE r.niv_token_candidate AND NOT r.original_niv)::integer AS niv_token_not_original_n,
    COUNT(*) FILTER (WHERE r.device_candidate AND NOT r.inactive_or_empty)::integer AS niv_device_candidate_n,
    COUNT(*) FILTER (WHERE r.original_niv AND r.entry_offset_min>t.cutoff_min)::integer AS niv_entry_after_cutoff_n,
    LEFT(STRING_AGG(DISTINCT r.label || ' = ' || r.value, ' | ' ORDER BY r.label || ' = ' || r.value) FILTER (WHERE r.original_niv OR r.niv_token_candidate),4000) AS niv_label_value_pairs,
    COUNT(*) FILTER (WHERE r.offset_min=s.latest_support_offset_min)::integer AS resp_rows_at_selected_offset_n,
    COUNT(*) FILTER (WHERE r.offset_min=s.latest_support_offset_min AND r.entry_offset_min<=t.cutoff_min)::integer AS resp_rows_at_selected_offset_entry_by_cutoff_n
 FROM tmp_eicu_e_resp_raw r
 WHERE r.patientunitstayid=t.patientunitstayid AND r.offset_min BETWEEN 0 AND t.cutoff_min
) r ON TRUE
LEFT JOIN LATERAL (
 SELECT
    (COUNT(*) FILTER (WHERE q.has_niv_evidence=1)::integer>0)::integer AS niv_state_evidence_any,
    (COUNT(*) FILTER (WHERE q.support_state='NIV')::integer>0)::integer AS niv_state_only_any,
    COUNT(*) FILTER (WHERE q.support_state='NIV')::integer AS niv_state_only_n,
    MIN(q.offset_min) FILTER (WHERE q.support_state='NIV') AS niv_state_first_offset,
    MAX(q.offset_min) FILTER (WHERE q.support_state='NIV') AS niv_state_last_offset,
    COUNT(*) FILTER (WHERE q.has_imv_evidence=1 AND q.has_niv_evidence=1)::integer AS niv_imv_same_offset_n,
    (COUNT(*) FILTER (WHERE q.has_imv_evidence=1)::integer>0)::integer AS imv_chart_evidence_any,
    MIN(q.offset_min) FILTER (WHERE q.has_imv_evidence=1) AS imv_chart_first_offset,
    MAX(q.offset_min) FILTER (WHERE q.has_imv_evidence=1) AS imv_chart_last_offset,
    COUNT(*) FILTER (WHERE q.has_imv_evidence=1)::integer AS imv_chart_offset_n,
    COALESCE((MIN(q.offset_min) FILTER (WHERE q.support_state='NIV')) < (MAX(q.offset_min) FILTER (WHERE q.support_state='IMV')),FALSE)::integer AS niv_then_imv_chart_sequence,
    COALESCE((MIN(q.offset_min) FILTER (WHERE q.support_state='NIV')) < (MIN(q.offset_min) FILTER (WHERE q.support_state='IMV')),FALSE)::integer AS first_niv_before_first_imv_chart
 FROM tmp_eicu_d_resp_states q
 WHERE q.patientunitstayid=t.patientunitstayid AND q.offset_min BETWEEN 0 AND t.cutoff_min
) q ON TRUE
LEFT JOIN LATERAL (
 SELECT
    COUNT(*)::integer AS treatment_record_n,
    (COUNT(*) FILTER (WHERE tr.niv_candidate)::integer>0)::integer AS niv_treatment_candidate_any,
    LEFT(STRING_AGG(DISTINCT tr.treatmentstring, ' | ' ORDER BY tr.treatmentstring) FILTER (WHERE tr.niv_candidate),4000) AS niv_treatment_candidate_paths,
    (COUNT(*) FILTER (WHERE tr.imv_candidate)::integer>0)::integer AS imv_treatment_candidate_any
 FROM tmp_eicu_e_treatment tr
 WHERE tr.patientunitstayid=t.patientunitstayid AND tr.offset_min BETWEEN 0 AND t.cutoff_min
) tr ON TRUE
LEFT JOIN LATERAL (
 SELECT
    (COUNT(*) FILTER (WHERE ((i.end_offset_min IS NOT NULL AND i.end_offset_min>=0) OR (i.end_offset_min IS NULL AND i.start_offset_min>=0)))::integer>0)::integer AS vent_interval_window_evidence_any,
    COUNT(*) FILTER (WHERE ((i.end_offset_min IS NOT NULL AND i.end_offset_min>=0) OR (i.end_offset_min IS NULL AND i.start_offset_min>=0)))::integer AS vent_interval_window_n,
    COUNT(*) FILTER (WHERE ((i.end_offset_min IS NOT NULL AND i.end_offset_min>=t.cutoff_min) OR (i.end_offset_min IS NULL AND i.start_offset_min>=t.cutoff_min-240)))::integer AS vent_interval_matching_cutoff_n,
    COUNT(*) FILTER (WHERE ((i.end_offset_min IS NOT NULL AND i.end_offset_min>=t.cutoff_min) OR (i.end_offset_min IS NULL AND i.start_offset_min>=t.cutoff_min-240)) AND i.record_offset_min<=t.cutoff_min)::integer AS vent_interval_matching_entered_by_cutoff_n,
    COUNT(*) FILTER (WHERE ((i.end_offset_min IS NOT NULL AND i.end_offset_min>=t.cutoff_min) OR (i.end_offset_min IS NULL AND i.start_offset_min>=t.cutoff_min-240)) AND i.record_offset_min>t.cutoff_min)::integer AS vent_interval_matching_entered_late_n,
    COUNT(*) FILTER (WHERE ((i.end_offset_min IS NOT NULL AND i.end_offset_min>=t.cutoff_min) OR (i.end_offset_min IS NULL AND i.start_offset_min>=t.cutoff_min-240)) AND i.record_offset_min IS NULL)::integer AS vent_interval_matching_entry_unknown_n,
    MIN(i.start_offset_min) FILTER (WHERE ((i.end_offset_min IS NOT NULL AND i.end_offset_min>=0) OR (i.end_offset_min IS NULL AND i.start_offset_min>=0))) AS vent_interval_start_min
 FROM tmp_eicu_e_interval_record i
 WHERE i.patientunitstayid=t.patientunitstayid AND i.start_offset_min<=t.cutoff_min
) iv ON TRUE
LEFT JOIN LATERAL (
 SELECT
    (COUNT(*) FILTER (WHERE TRUE)::integer>0)::integer AS invasive_airway_any,
    COUNT(*)::integer AS invasive_airway_n,
    LEFT(STRING_AGG(DISTINCT a.airwaytype, ' | ' ORDER BY a.airwaytype) FILTER (WHERE TRUE),4000) AS airway_types
 FROM tmp_eicu_d_airway a
 WHERE a.patientunitstayid=t.patientunitstayid AND a.offset_min BETWEEN 0 AND t.cutoff_min
) aw ON TRUE
LEFT JOIN LATERAL (
 SELECT
    (COUNT(*) FILTER (WHERE m.original_vasopressor)::integer>0)::integer AS vasopressor_medication_any,
    COUNT(*) FILTER (WHERE m.original_vasopressor)::integer AS vasopressor_medication_n,
    (COUNT(*) FILTER (WHERE m.original_vasopressor AND m.valid_noncancelled_order)::integer>0)::integer AS vasopressor_medication_noncancelled_any,
    COUNT(*) FILTER (WHERE m.original_vasopressor AND m.cancelled='yes')::integer AS vasopressor_medication_cancelled_n,
    COUNT(*) FILTER (WHERE m.original_vasopressor AND m.cancelled NOT IN ('yes','no'))::integer AS vasopressor_medication_unknown_cancel_n,
    COUNT(*) FILTER (WHERE m.original_vasopressor AND m.stop_offset_min<m.start_offset_min)::integer AS vasopressor_medication_invalid_interval_n,
    COUNT(*) FILTER (WHERE m.original_vasopressor AND m.order_offset_min>t.cutoff_min)::integer AS vasopressor_medication_order_late_n,
    COUNT(*) FILTER (WHERE m.original_vasopressor AND m.agent IS NULL)::integer AS vasopressor_medication_unmapped_name_n,
    LEFT(STRING_AGG(DISTINCT COALESCE(m.local_drugnameid,'[no id]') || ':' || m.drugname, ' | ' ORDER BY COALESCE(m.local_drugnameid,'[no id]') || ':' || m.drugname) FILTER (WHERE m.original_vasopressor),4000) AS vasopressor_medication_names,
    (COUNT(*) FILTER (WHERE m.agent IN ('propofol','dexmedetomidine','midazolam') AND m.valid_noncancelled_order)::integer>0)::integer AS sedative_order_any,
    (COUNT(*) FILTER (WHERE m.agent IN ('propofol','dexmedetomidine','midazolam','fentanyl') AND m.valid_noncancelled_order)::integer>0)::integer AS sedative_or_fentanyl_order_any,
    (COUNT(*) FILTER (WHERE m.agent IN ('propofol','dexmedetomidine','midazolam','fentanyl') AND m.valid_noncancelled_order AND m.continuous_order_label)::integer>0)::integer AS sedative_or_fentanyl_continuous_order_any,
    LEFT(STRING_AGG(DISTINCT m.drugname, ' | ' ORDER BY m.drugname) FILTER (WHERE m.agent IN ('propofol','dexmedetomidine','midazolam','fentanyl')),4000) AS sedative_order_names,
    COUNT(*)::integer AS medication_source_overlap_n
 FROM tmp_eicu_e_med m
 WHERE m.patientunitstayid=t.patientunitstayid AND ((m.stop_offset_min IS NOT NULL AND m.start_offset_min<=t.cutoff_min AND m.stop_offset_min>=0) OR (m.stop_offset_min IS NULL AND m.start_offset_min BETWEEN 0 AND t.cutoff_min))
) m ON TRUE
LEFT JOIN LATERAL (
 SELECT
    (COUNT(*) FILTER (WHERE f.original_vasopressor)::integer>0)::integer AS vasopressor_infusion_any,
    COUNT(*) FILTER (WHERE f.original_vasopressor)::integer AS vasopressor_infusion_record_n,
    (COUNT(*) FILTER (WHERE f.original_vasopressor AND f.positive_rate_unconflicted)::integer>0)::integer AS vasopressor_positive_rate_any,
    (COUNT(*) FILTER (WHERE f.original_vasopressor AND f.positive_drugrate_unconflicted)::integer>0)::integer AS vasopressor_positive_drugrate_any,
    COUNT(*) FILTER (WHERE f.original_vasopressor AND f.pump_only_positive)::integer AS vasopressor_pump_only_positive_n,
    COUNT(*) FILTER (WHERE f.original_vasopressor AND f.stop_or_zero_evidence)::integer AS vasopressor_stop_or_zero_n,
    COUNT(*) FILTER (WHERE f.original_vasopressor AND NOT f.positive_rate_evidence AND NOT f.stop_or_zero_evidence)::integer AS vasopressor_unknown_rate_n,
    COUNT(*) FILTER (WHERE f.original_vasopressor AND f.positive_rate_evidence AND f.stop_or_zero_evidence)::integer AS vasopressor_positive_stop_conflict_n,
    (COUNT(*) FILTER (WHERE f.agent IN ('norepinephrine','epinephrine','phenylephrine','vasopressin','dopamine') AND f.positive_rate_unconflicted)::integer>0)::integer AS vasopressor_name_positive_any,
    LEFT(STRING_AGG(DISTINCT f.drugname, ' | ' ORDER BY f.drugname) FILTER (WHERE f.original_vasopressor),4000) AS vasopressor_infusion_names,
    (COUNT(*) FILTER (WHERE f.agent IN ('propofol','dexmedetomidine','midazolam'))::integer>0)::integer AS sedative_infusion_record_any,
    (COUNT(*) FILTER (WHERE f.agent IN ('propofol','dexmedetomidine','midazolam') AND f.positive_rate_unconflicted)::integer>0)::integer AS sedative_positive_rate_any,
    (COUNT(*) FILTER (WHERE f.agent IN ('propofol','dexmedetomidine','midazolam','fentanyl'))::integer>0)::integer AS sedative_or_fentanyl_infusion_record_any,
    (COUNT(*) FILTER (WHERE f.agent IN ('propofol','dexmedetomidine','midazolam','fentanyl') AND f.positive_rate_unconflicted)::integer>0)::integer AS sedative_or_fentanyl_positive_rate_any,
    (COUNT(*) FILTER (WHERE f.agent IN ('propofol','dexmedetomidine','midazolam','fentanyl') AND f.positive_drugrate_unconflicted)::integer>0)::integer AS sedative_or_fentanyl_positive_drugrate_any,
    COUNT(*) FILTER (WHERE f.agent IN ('propofol','dexmedetomidine','midazolam','fentanyl') AND f.pump_only_positive)::integer AS sedative_or_fentanyl_pump_only_positive_n,
    COUNT(*) FILTER (WHERE f.agent IN ('propofol','dexmedetomidine','midazolam','fentanyl') AND NOT f.positive_rate_evidence AND NOT f.stop_or_zero_evidence)::integer AS sedative_or_fentanyl_unknown_rate_n,
    COUNT(*) FILTER (WHERE f.agent IN ('propofol','dexmedetomidine','midazolam','fentanyl') AND f.stop_or_zero_evidence)::integer AS sedative_or_fentanyl_stop_or_zero_n,
    LEFT(STRING_AGG(DISTINCT f.drugname, ' | ' ORDER BY f.drugname) FILTER (WHERE f.agent IN ('propofol','dexmedetomidine','midazolam','fentanyl')),4000) AS sedative_infusion_names,
    (COUNT(*) FILTER (WHERE f.agent='norepinephrine' AND f.positive_rate_unconflicted)::integer>0)::integer AS norepinephrine_positive_rate_any,
    (COUNT(*) FILTER (WHERE f.agent='epinephrine' AND f.positive_rate_unconflicted)::integer>0)::integer AS epinephrine_positive_rate_any,
    (COUNT(*) FILTER (WHERE f.agent='phenylephrine' AND f.positive_rate_unconflicted)::integer>0)::integer AS phenylephrine_positive_rate_any,
    (COUNT(*) FILTER (WHERE f.agent='vasopressin' AND f.positive_rate_unconflicted)::integer>0)::integer AS vasopressin_positive_rate_any,
    (COUNT(*) FILTER (WHERE f.agent='dopamine' AND f.positive_rate_unconflicted)::integer>0)::integer AS dopamine_positive_rate_any,
    (COUNT(*) FILTER (WHERE f.agent='propofol' AND f.positive_rate_unconflicted)::integer>0)::integer AS propofol_positive_rate_any,
    (COUNT(*) FILTER (WHERE f.agent='dexmedetomidine' AND f.positive_rate_unconflicted)::integer>0)::integer AS dexmedetomidine_positive_rate_any,
    (COUNT(*) FILTER (WHERE f.agent='midazolam' AND f.positive_rate_unconflicted)::integer>0)::integer AS midazolam_positive_rate_any,
    (COUNT(*) FILTER (WHERE f.agent='fentanyl' AND f.positive_rate_unconflicted)::integer>0)::integer AS fentanyl_positive_rate_any,
    COUNT(*)::integer AS infusion_source_record_n,
    (COUNT(*) FILTER (WHERE f.original_vasopressor AND f.positive_rate_evidence)>0)::integer AS vasopressor_positive_rate_including_conflicts_any,
    (COUNT(*) FILTER (WHERE f.agent IN ('propofol','dexmedetomidine','midazolam','fentanyl') AND f.positive_rate_evidence)>0)::integer AS sedative_or_fentanyl_positive_including_conflicts_any
 FROM tmp_eicu_e_infusion f
 WHERE f.patientunitstayid=t.patientunitstayid AND f.offset_min BETWEEN 0 AND t.cutoff_min
) f ON TRUE
LEFT JOIN LATERAL (
 SELECT
    (COUNT(*) FILTER (WHERE x.agent IN ('propofol','dexmedetomidine','midazolam') AND x.offset_min=t.gcs_offset_min AND x.any_positive AND NOT x.any_stop_or_zero)::integer>0)::integer AS gcs_sed_positive_exact,
    (COUNT(*) FILTER (WHERE x.agent IN ('propofol','dexmedetomidine','midazolam','fentanyl') AND x.offset_min=t.gcs_offset_min AND x.any_positive AND NOT x.any_stop_or_zero)::integer>0)::integer AS gcs_sed_or_fent_positive_exact,
    (COUNT(*) FILTER (WHERE x.agent IN ('propofol','dexmedetomidine','midazolam') AND x.any_positive AND NOT x.any_stop_or_zero)::integer>0)::integer AS gcs_sed_positive_prior2h,
    (COUNT(*) FILTER (WHERE x.agent IN ('propofol','dexmedetomidine','midazolam','fentanyl') AND x.any_positive AND NOT x.any_stop_or_zero)::integer>0)::integer AS gcs_sed_or_fent_positive_prior2h,
    (COUNT(*) FILTER (WHERE x.agent IN ('propofol','dexmedetomidine','midazolam','fentanyl'))::integer>0)::integer AS gcs_sed_or_fent_any_record_prior2h,
    COUNT(*) FILTER (WHERE x.agent IN ('propofol','dexmedetomidine','midazolam','fentanyl') AND x.conflict_at_offset)::integer AS gcs_sed_or_fent_conflict_prior2h_n
 FROM tmp_eicu_e_infusion_state x
 WHERE x.patientunitstayid=t.patientunitstayid AND x.offset_min BETWEEN GREATEST(0,t.gcs_offset_min-120) AND t.gcs_offset_min AND t.gcs_offset_min IS NOT NULL
) g ON TRUE
LEFT JOIN LATERAL (
 SELECT
    (COUNT(*) FILTER (WHERE y.agent IN ('propofol','dexmedetomidine','midazolam') AND y.any_positive AND NOT y.any_stop_or_zero)::integer>0)::integer AS gcs_sed_latest2h_positive_proxy,
    (COUNT(*) FILTER (WHERE y.any_positive AND NOT y.any_stop_or_zero)::integer>0)::integer AS gcs_sed_or_fent_latest2h_positive_proxy,
    COUNT(*) FILTER (WHERE NOT y.any_positive OR y.any_stop_or_zero)::integer AS gcs_sed_or_fent_latest2h_no_positive_n,
    LEFT(STRING_AGG(DISTINCT y.agent, ' | ' ORDER BY y.agent) FILTER (WHERE y.any_positive AND NOT y.any_stop_or_zero),4000) AS gcs_sed_or_fent_latest2h_agents
 FROM (SELECT DISTINCT ON (x.agent) x.* FROM tmp_eicu_e_infusion_state x
      WHERE x.patientunitstayid=t.patientunitstayid AND t.gcs_offset_min IS NOT NULL
        AND x.offset_min BETWEEN GREATEST(0,t.gcs_offset_min-120) AND t.gcs_offset_min AND x.agent IN ('propofol','dexmedetomidine','midazolam','fentanyl')
      ORDER BY x.agent,x.offset_min DESC) y
 WHERE TRUE
) gl ON TRUE
LEFT JOIN LATERAL (
 SELECT
    (COUNT(*) FILTER (WHERE TRUE)::integer>0)::integer AS gcs_sed_or_fent_order_prior2h,
    (COUNT(*) FILTER (WHERE y.stop_offset_min IS NOT NULL AND y.stop_offset_min>=t.gcs_offset_min)::integer>0)::integer AS gcs_sed_or_fent_order_known_overlap_at_gcs
 FROM tmp_eicu_e_med y
 WHERE y.patientunitstayid=t.patientunitstayid AND t.gcs_offset_min IS NOT NULL
    AND y.agent IN ('propofol','dexmedetomidine','midazolam','fentanyl') AND y.valid_noncancelled_order AND y.start_offset_min<=t.gcs_offset_min
    AND ((y.stop_offset_min IS NOT NULL AND y.stop_offset_min>=GREATEST(0,t.gcs_offset_min-120)) OR
         (y.stop_offset_min IS NULL AND y.start_offset_min>=GREATEST(0,t.gcs_offset_min-120)))
) gm ON TRUE
LEFT JOIN LATERAL (
 SELECT
    COUNT(*)::integer AS lactate_candidate_raw_n,
    COUNT(*) FILTER (WHERE l.canonical_name)::integer AS lactate_canonical_raw_n,
    COUNT(*) FILTER (WHERE l.valid_lactate)::integer AS lactate_valid_row_n,
    COUNT(*) FILTER (WHERE l.canonical_name AND NOT l.mmol_unit)::integer AS lactate_canonical_unknown_or_conflict_unit_n,
    COUNT(*) FILTER (WHERE l.canonical_name AND l.unit_conflict)::integer AS lactate_canonical_unit_conflict_n,
    COUNT(*) FILTER (WHERE l.canonical_name AND l.su='' AND l.iu='')::integer AS lactate_canonical_both_unit_empty_n,
    COUNT(*) FILTER (WHERE l.canonical_name AND NOT l.positive_finite)::integer AS lactate_canonical_nonpositive_or_invalid_n,
    COUNT(*) FILTER (WHERE l.valid_lactate AND l.lab_value>30)::integer AS lactate_gt30_n,
    COUNT(*) FILTER (WHERE l.valid_lactate AND l.revised_offset_min>t.cutoff_min)::integer AS lactate_valid_revised_after_cutoff_n,
    COUNT(*) FILTER (WHERE l.valid_lactate AND l.revised_offset_min IS NULL)::integer AS lactate_valid_missing_revised_offset_n,
    LEFT(STRING_AGG(DISTINCT COALESCE(l.labname,'[NULL]') || ': ' || COALESCE(l.system_unit,'[NULL]') || ' / ' || COALESCE(l.interface_unit,'[NULL]'), ' | ' ORDER BY COALESCE(l.labname,'[NULL]') || ': ' || COALESCE(l.system_unit,'[NULL]') || ' / ' || COALESCE(l.interface_unit,'[NULL]')) FILTER (WHERE TRUE),4000) AS lactate_candidate_names_units,
    COUNT(*) FILTER (WHERE l.canonical_name AND l.positive_finite)::integer AS lactate_canonical_positive_raw_n,
    MAX(l.lab_value) FILTER (WHERE l.canonical_name AND l.positive_finite) AS lactate_canonical_positive_raw_max_unvalidated_unit,
    (ARRAY_AGG(l.lab_value ORDER BY l.offset_min DESC,l.revised_offset_min DESC NULLS LAST,l.labid DESC)
      FILTER (WHERE l.canonical_name AND l.positive_finite))[1] AS lactate_canonical_positive_raw_last_unvalidated_unit,
    LEFT(STRING_AGG(DISTINCT COALESCE(l.local_labnameid,'[no id]') || ':' || COALESCE(l.labname,'[NULL]'), ' | '
      ORDER BY COALESCE(l.local_labnameid,'[no id]') || ':' || COALESCE(l.labname,'[NULL]')),4000) AS lactate_candidate_local_ids
 FROM tmp_eicu_e_lactate l
 WHERE l.patientunitstayid=t.patientunitstayid AND l.offset_min BETWEEN -360 AND t.cutoff_min
) l ON TRUE
LEFT JOIN LATERAL (
 SELECT
    COUNT(*)::integer AS lactate_valid_n,
    (COUNT(*) FILTER (WHERE TRUE)::integer>0)::integer AS lactate_available,
    MAX(z.lab_value) AS lactate_max,
    MAX(z.offset_min) AS lactate_last_offset,
    (ARRAY_AGG(z.lab_value ORDER BY z.offset_min DESC))[1] AS lactate_last,
    (ARRAY_AGG(z.revised_offset_min ORDER BY z.offset_min DESC))[1] AS lactate_last_revised_offset
 FROM (SELECT DISTINCT ON (l.offset_min) l.* FROM tmp_eicu_e_lactate l
     WHERE l.patientunitstayid=t.patientunitstayid AND l.offset_min BETWEEN -360 AND t.cutoff_min AND l.valid_lactate
     ORDER BY l.offset_min,l.revised_offset_min DESC NULLS LAST,l.labid DESC) z
 WHERE TRUE
) ll ON TRUE
LEFT JOIN LATERAL (
 SELECT
    (COUNT(*) FILTER (WHERE TRUE)::integer>0)::integer AS lactate_revised_by_cutoff_available,
    (ARRAY_AGG(z.lab_value ORDER BY z.offset_min DESC))[1] AS lactate_revised_by_cutoff_last
 FROM (SELECT DISTINCT ON (l.offset_min) l.* FROM tmp_eicu_e_lactate l
     WHERE l.patientunitstayid=t.patientunitstayid AND l.offset_min BETWEEN -360 AND t.cutoff_min AND l.valid_lactate
       AND l.revised_offset_min<=t.cutoff_min
     ORDER BY l.offset_min,l.revised_offset_min DESC NULLS LAST,l.labid DESC) z
 WHERE TRUE
) lr ON TRUE
LEFT JOIN LATERAL (
 SELECT q.support_state,q.offset_min
 FROM tmp_eicu_e_resp_states_known q
 WHERE q.patientunitstayid=t.patientunitstayid AND q.cutoff_min=t.cutoff_min
   AND q.offset_min BETWEEN t.cutoff_min-240 AND t.cutoff_min
 ORDER BY q.offset_min DESC LIMIT 1
) krs ON TRUE
LEFT JOIN LATERAL (
 SELECT COUNT(*)::integer AS known_airway_n
 FROM tmp_eicu_e_airway_known a
 WHERE a.patientunitstayid=t.patientunitstayid
   AND a.offset_min BETWEEN t.cutoff_min-240 AND t.cutoff_min
) kaw ON TRUE;
CREATE UNIQUE INDEX tmp_eicu_e_long_idx ON tmp_eicu_e_long(patientunitstayid,cutoff_min);
ANALYZE tmp_eicu_e_long;

-- ============================================================================
-- STEP 15A. Corrected descriptive-evidence targets (index 6h; landmark 6/12/24h).
-- The existing E-long table and original main model predictors stay unchanged.
-- ============================================================================
CREATE TEMP TABLE tmp_eicu_e_v2_targets ON COMMIT PRESERVE ROWS AS
SELECT patientunitstayid,360::integer AS cutoff_min FROM tmp_eicu_e_v2_scope
UNION ALL
SELECT s.patientunitstayid,k.cutoff_min
FROM tmp_eicu_e_v2_scope s CROSS JOIN (VALUES (720),(1440)) k(cutoff_min)
WHERE s.in_landmark=1;
CREATE UNIQUE INDEX tmp_eicu_e_v2_targets_idx ON tmp_eicu_e_v2_targets(patientunitstayid,cutoff_min);
ANALYZE tmp_eicu_e_v2_targets;

-- ============================================================================
-- STEP 15B. Specific NIV device/mode documentation.
-- Rules use the observed E-v1 labels (O2 device, oxygen delivery method,
-- BiPAP delivery mode, non-invasive ventilation mode). Numeric CPAP/PEEP,
-- SBT, NIV alarms/settings alone and ordinary oxygen are not enough.
-- Keep a conflict flag when the SAME OFFSET also has the original mapped IMV
-- evidence. Conflict does not prove either state wrong. The unconflicted
-- chart indicator excludes these offsets; treatment evidence remains separate.
-- ============================================================================
CREATE TEMP TABLE tmp_eicu_e_v2_niv_chart ON COMMIT PRESERVE ROWS AS
WITH cand AS (
 SELECT r.patientunitstayid,r.offset_min,r.label,r.value,
        r.observed_offset_min,r.entry_offset_min,
        (r.label ~ '(^|[^a-z])(o2 device|oxygen delivery method|oxygen delivery device|respiratory support device|bipap delivery mode|bi-pap delivery mode|non[- ]?invasive ventilation mode|niv mode)([^a-z]|$)') AS specific_context,
        (r.label ~ '(^|[^a-z])(bipap delivery mode|bi-pap delivery mode|non[- ]?invasive ventilation mode|niv mode)([^a-z]|$)') AS explicit_niv_context,
        (r.value ~ '(^|[^a-z])(bi[- ]?pap|bilevel|bi-level|avaps|nippv|nppv|niv|cpap|non[- ]?invasive (positive pressure |mechanical )?ventilation)([^a-z]|$)') AS named_niv_value,
        (r.value ~ '^(s[ /-]?t|spontaneous[ /-]timed|spontaneous timed|spontaneous/timed|spontaneous|timed|s|t|face mask|facial mask|nasal mask|full face mask)$') AS explicit_context_mode_value,
        (r.inactive_or_empty OR r.value ~ '(nasal cannula|high flow nasal|hfnc|room air|non[- ]?rebreather|venturi|trach(eostomy)? collar|t[- ]piece|simple mask|aerosol mask|endotracheal|(^|[^a-z])ett([^a-z]|$))') AS non_niv_or_inactive
 FROM tmp_eicu_e_resp_raw r
 WHERE r.original_niv OR r.niv_token_candidate OR r.device_candidate
    OR r.value ~ '(bilevel|bi-level|nippv|nppv|(^|[^a-z])niv([^a-z]|$))'
), accepted AS (
 SELECT c.*
 FROM cand c
 WHERE NOT c.non_niv_or_inactive
   AND ((c.specific_context AND c.named_niv_value)
        OR (c.explicit_niv_context AND c.explicit_context_mode_value))
)
SELECT a.patientunitstayid,a.offset_min,a.label,a.value,
       a.observed_offset_min,a.entry_offset_min,
       COALESCE(q.has_imv_evidence=1,FALSE) AS same_offset_mapped_imv_conflict
FROM accepted a
LEFT JOIN tmp_eicu_d_resp_states q
 ON q.patientunitstayid=a.patientunitstayid AND q.offset_min=a.offset_min;
CREATE INDEX tmp_eicu_e_v2_niv_chart_idx ON tmp_eicu_e_v2_niv_chart(patientunitstayid,offset_min);
ANALYZE tmp_eicu_e_v2_niv_chart;

-- ============================================================================
-- STEP 15C. Corrected pressor medication orders.
-- Explicit name/alias matching only (not drugnameid), with word boundaries.
-- Reject local anesthetic combinations and non-systemic preparations/routes.
-- The primary order evidence requires a noncancelled, valid interval and
-- explicit IV/IO route or a parenteral/infusion formulation when the route is
-- absent/unknown/generic injection. Unknown route without corroborating
-- formulation is retained separately. An order is NOT proof of administration.
-- IM, SC, topical, eye, nasal, oral, inhaled, local and other routes are not
-- treated as IV/IO pressor orders. Original IDs are QC provenance only.
-- ============================================================================
CREATE TEMP TABLE tmp_eicu_e_v2_vaso_med ON COMMIT PRESERVE ROWS AS
WITH named AS (
 SELECT m.*,
   CASE
    WHEN drugname ~ '(^|[^a-z])(norepinephrine|noradrenaline|levophed)([^a-z]|$)' THEN 'norepinephrine'
    WHEN drugname ~ '(^|[^a-z])(epinephrine|adrenaline|adrenalin)([^a-z]|$)' THEN 'epinephrine'
    WHEN drugname ~ '(^|[^a-z])(phenylephrine|neo[- ]?synephrine)([^a-z]|$)' THEN 'phenylephrine'
    WHEN drugname ~ '(^|[^a-z])(vasopressin|pitressin|vasostrict)([^a-z]|$)' THEN 'vasopressin'
    WHEN drugname ~ '(^|[^a-z])(dopamine|intropin)([^a-z]|$)' THEN 'dopamine'
    ELSE NULL END AS vaso_agent,
   (drugname ~ '(lidocaine|lignocaine|prilocaine|bupivacaine|ropivacaine|mepivacaine|procaine|tetracaine|local anesthe|local anaesthe|ophthalm|nasal spray|nose drop|eye drop|topical|racemic|racepinephrine|epipen|auto[- ]?injector|acetaminophen|paracetamol|dextromethorphan|guaifenesin|chlorpheniramine|promethazine|pheniramine|cold and flu|cold & flu|decongestant)') AS excluded_name,
   (route ~ '(^|[^a-z])(iv|i[.]v[.]?|ivp|ivpb|intravenous|intra[- ]?venous|intravascular|io|intra[- ]?osseous)([^a-z]|$)') AS explicit_iv_io_route,
   (route ~ '(^|[^a-z])(po|p[.]o[.]?|oral|by mouth|topical|ophth|ophthalmic|eye|nasal|intranasal|inhalation|inhaled|nebulized|nebulization|subcutaneous|subcut|sc|sq|im|intramuscular|intradermal|local|infiltration|epidural|intrathecal|rectal|transdermal|buccal|sublingual|enteral|peg|ng|og)([^a-z]|$)') AS excluded_route,
   (route IN ('','unknown','not specified','unspecified','other','injection','injectable','parenteral','not available','n/a','na')) AS nonspecific_route,
   (drugname ~ '(^|[^a-z])(inj|ij|injection|injectable|iv|intravenous|infusion|amp|ampule|ampoule|vial|drip|premix|prmx|d5w|ns)([^a-z]|$)') AS parenteral_formulation
 FROM tmp_eicu_e_med m
), flags AS (
 SELECT n.*,
    (n.vaso_agent IS NOT NULL AND NOT n.excluded_name AND NOT n.excluded_route) AS eligible_name_route,
    (n.explicit_iv_io_route OR (n.nonspecific_route AND n.parenteral_formulation)) AS corroborated_parenteral_route
 FROM named n
 WHERE n.vaso_agent IS NOT NULL OR n.original_vasopressor
)
SELECT f.*,
       (f.eligible_name_route AND f.valid_noncancelled_order) AS eligible_noncancelled_name_order,
       (f.eligible_name_route AND f.valid_noncancelled_order AND f.corroborated_parenteral_route) AS eligible_systemic_order
FROM flags f;
CREATE INDEX tmp_eicu_e_v2_vaso_med_idx ON tmp_eicu_e_v2_vaso_med(patientunitstayid,start_offset_min);
ANALYZE tmp_eicu_e_v2_vaso_med;

-- ============================================================================
-- STEP 15D. Corrected pressor infusion evidence.
-- Only five agents identified by drug name/alias. Exclude volume-only labels
-- (including observed 'norepinephrine volume (ml) (ml/hr)'), local/combination
-- preparations. Positive drug rate and pump-only evidence separately retained.
-- A same-agent/same-offset stop or zero conflicts with positive evidence and
-- prevents that offset being treated as unconflicted. No duration inference.
-- ============================================================================
CREATE TEMP TABLE tmp_eicu_e_v2_vaso_inf_state ON COMMIT PRESERVE ROWS AS
WITH named AS (
 SELECT f.*,
   CASE
    WHEN drugname ~ '(^|[^a-z])(norepinephrine|noradrenaline|levophed)([^a-z]|$)' THEN 'norepinephrine'
    WHEN drugname ~ '(^|[^a-z])(epinephrine|adrenaline|adrenalin)([^a-z]|$)' THEN 'epinephrine'
    WHEN drugname ~ '(^|[^a-z])(phenylephrine|neo[- ]?synephrine)([^a-z]|$)' THEN 'phenylephrine'
    WHEN drugname ~ '(^|[^a-z])(vasopressin|pitressin|vasostrict)([^a-z]|$)' THEN 'vasopressin'
    WHEN drugname ~ '(^|[^a-z])(dopamine|intropin)([^a-z]|$)' THEN 'dopamine'
    ELSE NULL END AS vaso_agent,
   (drugname ~ '(^|[^a-z])(volume|total infused|total infusion|cumulative|intake)([^a-z]|$)'
    OR drugname ~ '(lidocaine|lignocaine|prilocaine|bupivacaine|ropivacaine|mepivacaine|procaine|tetracaine|local anesthe|local anaesthe|ophthalm|nasal spray|nose drop|eye drop|topical|racemic|racepinephrine|epipen|auto[- ]?injector|acetaminophen|paracetamol|dextromethorphan|guaifenesin|chlorpheniramine|promethazine|pheniramine|cold and flu|cold & flu|decongestant)') AS excluded_volume_or_local
 FROM tmp_eicu_e_infusion f
), flags AS (
 SELECT n.*,(n.vaso_agent IS NOT NULL AND NOT n.excluded_volume_or_local) AS eligible_rate_record
 FROM named n WHERE n.vaso_agent IS NOT NULL OR n.original_vasopressor
), grouped AS (
 SELECT patientunitstayid,offset_min,vaso_agent,
        COUNT(*) FILTER (WHERE eligible_rate_record)::integer AS eligible_record_n,
        BOOL_OR(eligible_rate_record AND positive_rate_evidence) AS any_positive,
        BOOL_OR(eligible_rate_record AND stop_or_zero_evidence) AS any_stop_or_zero,
        BOOL_OR(eligible_rate_record AND positive_drugrate_unconflicted) AS any_positive_drugrate,
        BOOL_OR(eligible_rate_record AND pump_only_positive) AS any_pump_only,
        COUNT(*) FILTER (WHERE excluded_volume_or_local)::integer AS excluded_n,
        LEFT(STRING_AGG(DISTINCT drugname,' | ' ORDER BY drugname) FILTER (WHERE eligible_rate_record),4000) AS eligible_names,
        LEFT(STRING_AGG(DISTINCT drugname,' | ' ORDER BY drugname) FILTER (WHERE excluded_volume_or_local),4000) AS excluded_names
 FROM flags GROUP BY patientunitstayid,offset_min,vaso_agent
)
SELECT g.*,
       (g.any_positive AND g.any_stop_or_zero) AS positive_stop_conflict,
       (g.any_positive AND NOT g.any_stop_or_zero) AS positive_unconflicted,
       (g.any_positive_drugrate AND NOT g.any_stop_or_zero) AS positive_drugrate_unconflicted,
       (g.any_pump_only AND NOT g.any_positive_drugrate AND NOT g.any_stop_or_zero) AS pump_only_unconflicted
FROM grouped g;
CREATE INDEX tmp_eicu_e_v2_vaso_inf_state_idx ON tmp_eicu_e_v2_vaso_inf_state(patientunitstayid,offset_min);
ANALYZE tmp_eicu_e_v2_vaso_inf_state;

-- ============================================================================
-- STEP 15E. Corrected evidence, all index 6h and landmark 6/12/24h.
-- Treatment paths restricted to the observed E-v1 exact NIV path families.
-- They are documented treatment entries, not measured start/stop times.
-- The union is a corrected documented-evidence descriptor, not a claim of
-- fully ascertained actual therapy. Keep its sources and legacy comparison.
-- ============================================================================
CREATE TEMP TABLE tmp_eicu_e_v2_corrected ON COMMIT PRESERVE ROWS AS
WITH assembled AS (
 SELECT t.patientunitstayid,t.cutoff_min,
    nc.niv_specific_chart_any,nc.niv_specific_chart_unconflicted_any,
    nc.niv_specific_chart_conflict_n,nc.niv_specific_chart_n,nc.niv_specific_chart_labels,
    tr.niv_treatment_validated_any,tr.niv_treatment_validated_paths,tr.niv_treatment_other_candidate_paths,
    ((nc.niv_specific_chart_unconflicted_any=1) OR (tr.niv_treatment_validated_any=1))::integer AS niv_documented_evidence_any,
    ((nc.niv_specific_chart_unconflicted_any=1) AND (tr.niv_treatment_validated_any=1))::integer AS niv_both_sources_any,
    oldn.niv_legacy_any,
    mo.vaso_name_order_any,mo.vaso_systemic_order_any,mo.vaso_order_uncertain_route_any,
    mo.vaso_order_excluded_local_n,mo.vaso_order_cancelled_or_unknown_n,
    mo.vaso_order_unmapped_legacy_n,mo.vaso_order_unmapped_legacy_names,
    mo.vaso_order_eligible_names,mo.vaso_order_route_labels,mo.vaso_order_late_n,
    fi.vaso_infusion_agent_record_any,fi.vaso_infusion_positive_any,
    fi.vaso_infusion_positive_drugrate_any,fi.vaso_infusion_pump_only_any,
    fi.vaso_infusion_conflict_n,fi.vaso_infusion_eligible_names,
    fi.vaso_infusion_excluded_volume_or_local_n,fi.vaso_infusion_excluded_names,
    ((mo.vaso_systemic_order_any=1) OR (fi.vaso_infusion_positive_any=1))::integer AS vaso_documented_evidence_any,
    ((mo.vaso_systemic_order_any=1) AND (fi.vaso_infusion_positive_any=1))::integer AS vaso_both_sources_any,
    ((oldm.legacy_med_any=1) OR (oldf.legacy_inf_any=1))::integer AS vaso_legacy_any,
    fi.norepinephrine_corrected_positive_rate_any,fi.epinephrine_corrected_positive_rate_any,
    fi.phenylephrine_corrected_positive_rate_any,fi.vasopressin_corrected_positive_rate_any,
    fi.dopamine_corrected_positive_rate_any
 FROM tmp_eicu_e_v2_targets t
 LEFT JOIN LATERAL (
   SELECT (COUNT(*)>0)::integer AS niv_specific_chart_any,
          (COUNT(*) FILTER (WHERE NOT n.same_offset_mapped_imv_conflict)>0)::integer AS niv_specific_chart_unconflicted_any,
          COUNT(*) FILTER (WHERE n.same_offset_mapped_imv_conflict)::integer AS niv_specific_chart_conflict_n,
          COUNT(*)::integer AS niv_specific_chart_n,
          LEFT(STRING_AGG(DISTINCT n.label || ' = ' || n.value,' | ' ORDER BY n.label || ' = ' || n.value),4000) AS niv_specific_chart_labels
   FROM tmp_eicu_e_v2_niv_chart n
   WHERE n.patientunitstayid=t.patientunitstayid AND n.offset_min BETWEEN 0 AND t.cutoff_min
 ) nc ON TRUE
 LEFT JOIN LATERAL (
   SELECT (COUNT(*) FILTER (WHERE x.validated_path)>0)::integer AS niv_treatment_validated_any,
          LEFT(STRING_AGG(DISTINCT x.treatmentstring,' | ' ORDER BY x.treatmentstring) FILTER (WHERE x.validated_path),4000) AS niv_treatment_validated_paths,
          LEFT(STRING_AGG(DISTINCT x.treatmentstring,' | ' ORDER BY x.treatmentstring) FILTER (WHERE x.niv_candidate AND NOT x.validated_path),4000) AS niv_treatment_other_candidate_paths
   FROM (
     SELECT z.*,
       (LOWER(REGEXP_REPLACE(TRIM(COALESCE(z.treatmentstring,'')),'[[:space:]]*[|][[:space:]]*','|','g'))
        ~ '^pulmonary[|]ventilation and oxygenation[|](mechanical ventilation[|])?non-invasive ventilation([|](face mask|nasal mask))?$') AS validated_path
     FROM tmp_eicu_e_treatment z
     WHERE z.patientunitstayid=t.patientunitstayid AND z.offset_min BETWEEN 0 AND t.cutoff_min
   ) x
 ) tr ON TRUE
 LEFT JOIN LATERAL (
   SELECT (COUNT(*) FILTER (WHERE r.original_niv)>0)::integer AS niv_legacy_any
   FROM tmp_eicu_e_resp_raw r WHERE r.patientunitstayid=t.patientunitstayid AND r.offset_min BETWEEN 0 AND t.cutoff_min
 ) oldn ON TRUE
 LEFT JOIN LATERAL (
   SELECT (COUNT(*) FILTER (WHERE m.eligible_noncancelled_name_order)>0)::integer AS vaso_name_order_any,
          (COUNT(*) FILTER (WHERE m.eligible_systemic_order)>0)::integer AS vaso_systemic_order_any,
          (COUNT(*) FILTER (WHERE m.eligible_noncancelled_name_order AND NOT m.corroborated_parenteral_route)>0)::integer AS vaso_order_uncertain_route_any,
          COUNT(*) FILTER (WHERE m.vaso_agent IS NOT NULL AND (m.excluded_name OR m.excluded_route))::integer AS vaso_order_excluded_local_n,
          COUNT(*) FILTER (WHERE m.eligible_name_route AND NOT m.valid_noncancelled_order)::integer AS vaso_order_cancelled_or_unknown_n,
          COUNT(*) FILTER (WHERE m.original_vasopressor AND m.vaso_agent IS NULL)::integer AS vaso_order_unmapped_legacy_n,
          LEFT(STRING_AGG(DISTINCT COALESCE(m.local_drugnameid,'[no id]')||':'||m.drugname,' | ' ORDER BY COALESCE(m.local_drugnameid,'[no id]')||':'||m.drugname) FILTER (WHERE m.original_vasopressor AND m.vaso_agent IS NULL),4000) AS vaso_order_unmapped_legacy_names,
          LEFT(STRING_AGG(DISTINCT m.drugname,' | ' ORDER BY m.drugname) FILTER (WHERE m.eligible_systemic_order),4000) AS vaso_order_eligible_names,
          LEFT(STRING_AGG(DISTINCT m.drugname||' / '||COALESCE(NULLIF(m.route,''),'[missing route]'),' | ' ORDER BY m.drugname||' / '||COALESCE(NULLIF(m.route,''),'[missing route]')) FILTER (WHERE m.vaso_agent IS NOT NULL),4000) AS vaso_order_route_labels,
          COUNT(*) FILTER (WHERE m.eligible_systemic_order AND m.order_offset_min>t.cutoff_min)::integer AS vaso_order_late_n
   FROM tmp_eicu_e_v2_vaso_med m
   WHERE m.patientunitstayid=t.patientunitstayid AND
      ((m.stop_offset_min IS NOT NULL AND m.start_offset_min<=t.cutoff_min AND m.stop_offset_min>=0)
       OR (m.stop_offset_min IS NULL AND m.start_offset_min BETWEEN 0 AND t.cutoff_min))
 ) mo ON TRUE
 LEFT JOIN LATERAL (
   SELECT (COUNT(*) FILTER (WHERE f.eligible_record_n>0)>0)::integer AS vaso_infusion_agent_record_any,
          (COUNT(*) FILTER (WHERE f.positive_unconflicted)>0)::integer AS vaso_infusion_positive_any,
          (COUNT(*) FILTER (WHERE f.positive_drugrate_unconflicted)>0)::integer AS vaso_infusion_positive_drugrate_any,
          (COUNT(*) FILTER (WHERE f.pump_only_unconflicted)>0)::integer AS vaso_infusion_pump_only_any,
          COUNT(*) FILTER (WHERE f.positive_stop_conflict)::integer AS vaso_infusion_conflict_n,
          LEFT(STRING_AGG(DISTINCT f.eligible_names,' | ' ORDER BY f.eligible_names) FILTER (WHERE f.eligible_record_n>0),4000) AS vaso_infusion_eligible_names,
          COALESCE(SUM(f.excluded_n),0)::integer AS vaso_infusion_excluded_volume_or_local_n,
          LEFT(STRING_AGG(DISTINCT f.excluded_names,' | ' ORDER BY f.excluded_names) FILTER (WHERE f.excluded_n>0),4000) AS vaso_infusion_excluded_names,
          (COUNT(*) FILTER (WHERE f.vaso_agent='norepinephrine' AND f.positive_unconflicted)>0)::integer AS norepinephrine_corrected_positive_rate_any,
          (COUNT(*) FILTER (WHERE f.vaso_agent='epinephrine' AND f.positive_unconflicted)>0)::integer AS epinephrine_corrected_positive_rate_any,
          (COUNT(*) FILTER (WHERE f.vaso_agent='phenylephrine' AND f.positive_unconflicted)>0)::integer AS phenylephrine_corrected_positive_rate_any,
          (COUNT(*) FILTER (WHERE f.vaso_agent='vasopressin' AND f.positive_unconflicted)>0)::integer AS vasopressin_corrected_positive_rate_any,
          (COUNT(*) FILTER (WHERE f.vaso_agent='dopamine' AND f.positive_unconflicted)>0)::integer AS dopamine_corrected_positive_rate_any
   FROM tmp_eicu_e_v2_vaso_inf_state f
   WHERE f.patientunitstayid=t.patientunitstayid AND f.offset_min BETWEEN 0 AND t.cutoff_min
 ) fi ON TRUE
 LEFT JOIN LATERAL (
   SELECT (COUNT(*) FILTER (WHERE m.original_vasopressor)>0)::integer AS legacy_med_any
   FROM tmp_eicu_e_med m
   WHERE m.patientunitstayid=t.patientunitstayid AND
      ((m.stop_offset_min IS NOT NULL AND m.start_offset_min<=t.cutoff_min AND m.stop_offset_min>=0)
       OR (m.stop_offset_min IS NULL AND m.start_offset_min BETWEEN 0 AND t.cutoff_min))
 ) oldm ON TRUE
 LEFT JOIN LATERAL (
   SELECT (COUNT(*) FILTER (WHERE f.original_vasopressor)>0)::integer AS legacy_inf_any
   FROM tmp_eicu_e_infusion f
   WHERE f.patientunitstayid=t.patientunitstayid AND f.offset_min BETWEEN 0 AND t.cutoff_min
 ) oldf ON TRUE
)
SELECT a.*,
       (a.niv_legacy_any=1 AND a.niv_documented_evidence_any=0)::integer AS niv_legacy_only_any,
       (a.niv_legacy_any=0 AND a.niv_documented_evidence_any=1)::integer AS niv_new_only_any,
       (a.vaso_legacy_any=1 AND a.vaso_documented_evidence_any=0)::integer AS vaso_legacy_only_any,
       (a.vaso_legacy_any=0 AND a.vaso_documented_evidence_any=1)::integer AS vaso_new_only_any
FROM assembled a;
CREATE UNIQUE INDEX tmp_eicu_e_v2_corrected_idx ON tmp_eicu_e_v2_corrected(patientunitstayid,cutoff_min);
ANALYZE tmp_eicu_e_v2_corrected;

-- ============================================================================
-- STEP 15F. IMV interval provenance/airway corroboration, main cohort only.
-- Original IMV variable NOT recoded. Airwaytype on a respiratorycare record
-- can corroborate its CURRENT interval retrospectively, but may refer to the
-- status at documentation rather than the target time; NEVER assign the
-- current airwaytype to the prior interval. Tracheostomy is separate from
-- ETT and does not establish invasive ventilation by itself.
-- Chart evidence uses observed/fallback offset; entry-restricted evidence
-- also requires known entry time. Previous ventilation is not proof of
-- ongoing ventilation at cutoff. Audit categories are not gold standards.
-- ============================================================================
CREATE TEMP TABLE tmp_eicu_e_v2_imv_audit ON COMMIT PRESERVE ROWS AS
WITH detail AS (
 SELECT t.patientunitstayid,t.cutoff_min,s.imv_status,s.imv_source,
    ch.imv_pre_cutoff_mapped_chart_any,kh.imv_pre_cutoff_mapped_chart_entered_any,
    raw.imv_pre_cutoff_ett_chart_any,raw.imv_pre_cutoff_ett_chart_entered_any,
    aw.imv_pre_cutoff_rc_invasive_airway_any,ch.imv_recent_mapped_chart_any,
    iv.imv_cover_current_interval_n,iv.imv_cover_prior_interval_n,
    iv.imv_cover_current_invasive_airway_n,iv.imv_cover_current_trach_airway_n,
    iv.imv_cover_current_noninvasive_interface_n,iv.imv_cover_current_unknown_airway_n,
    iv.imv_cover_current_other_airway_n,iv.imv_cover_current_airway_labels,
    iv.imv_cover_prior_same_row_airway_labels_qc,
    iv.imv_cover_current_invasive_airway_entered_by_cutoff_n,
    iv.imv_cover_current_invasive_airway_late_n,
    (ch.imv_pre_cutoff_mapped_chart_any=1 OR raw.imv_pre_cutoff_ett_chart_any=1 OR
     aw.imv_pre_cutoff_rc_invasive_airway_any=1 OR iv.imv_cover_current_invasive_airway_n>0)::integer AS imv_retrospective_corrob_any,
    (kh.imv_pre_cutoff_mapped_chart_entered_any=1 OR raw.imv_pre_cutoff_ett_chart_entered_any=1 OR
     akw.known_invasive_airway_any=1 OR iv.imv_cover_current_invasive_airway_entered_by_cutoff_n>0)::integer AS imv_precutoff_documented_corrob_any
 FROM tmp_eicu_e_targets t
 JOIN tmp_eicu_d_support s ON s.patientunitstayid=t.patientunitstayid AND s.cutoff_min=t.cutoff_min AND s.context='cutoff'
 LEFT JOIN LATERAL (
   SELECT (COUNT(*) FILTER (WHERE q.has_imv_evidence=1)>0)::integer AS imv_pre_cutoff_mapped_chart_any,
          (COUNT(*) FILTER (WHERE q.has_imv_evidence=1 AND q.offset_min>=GREATEST(0,t.cutoff_min-240))>0)::integer AS imv_recent_mapped_chart_any
   FROM tmp_eicu_d_resp_states q WHERE q.patientunitstayid=t.patientunitstayid AND q.offset_min BETWEEN 0 AND t.cutoff_min
 ) ch ON TRUE
 LEFT JOIN LATERAL (
   SELECT (COUNT(*) FILTER (WHERE q.has_imv_evidence=1)>0)::integer AS imv_pre_cutoff_mapped_chart_entered_any
   FROM tmp_eicu_e_resp_states_known q WHERE q.patientunitstayid=t.patientunitstayid AND q.cutoff_min=t.cutoff_min AND q.offset_min BETWEEN 0 AND t.cutoff_min
 ) kh ON TRUE
 LEFT JOIN LATERAL (
   SELECT (COUNT(*)>0)::integer AS imv_pre_cutoff_ett_chart_any,
          (COUNT(*) FILTER (WHERE r.entry_offset_min<=t.cutoff_min AND r.observed_offset_min IS NOT NULL AND r.observed_offset_min<=t.cutoff_min)>0)::integer AS imv_pre_cutoff_ett_chart_entered_any
   FROM tmp_eicu_e_resp_raw r
   WHERE r.patientunitstayid=t.patientunitstayid AND r.offset_min BETWEEN 0 AND t.cutoff_min
     AND (r.label ~ '(airway type|airway device|artificial airway|o2 device|oxygen delivery|endotracheal tube|ett type)')
     AND r.value ~ '(^|[^a-z])(oral ett|nasal ett|endotracheal tube|endotracheal|ett|double[- ]lumen tube|cricothyrotomy)([^a-z]|$)'
     AND NOT r.inactive_or_empty AND r.value !~ '(extubat|removed|not intubated|no ett|no endotracheal)'
 ) raw ON TRUE
 LEFT JOIN LATERAL (
   SELECT (COUNT(*)>0)::integer AS imv_pre_cutoff_rc_invasive_airway_any
   FROM tmp_eicu_d_airway a WHERE a.patientunitstayid=t.patientunitstayid AND a.offset_min BETWEEN 0 AND t.cutoff_min
 ) aw ON TRUE
 LEFT JOIN LATERAL (
   SELECT (COUNT(*)>0)::integer AS known_invasive_airway_any
   FROM tmp_eicu_e_airway_known a WHERE a.patientunitstayid=t.patientunitstayid AND a.offset_min BETWEEN 0 AND t.cutoff_min
 ) akw ON TRUE
 LEFT JOIN LATERAL (
   SELECT COUNT(*) FILTER (WHERE x.interval_source='current_vent_interval')::integer AS imv_cover_current_interval_n,
          COUNT(*) FILTER (WHERE x.interval_source='prior_vent_interval')::integer AS imv_cover_prior_interval_n,
          COUNT(*) FILTER (WHERE x.interval_source='current_vent_interval' AND x.airway_class='invasive_airway')::integer AS imv_cover_current_invasive_airway_n,
          COUNT(*) FILTER (WHERE x.interval_source='current_vent_interval' AND x.airway_class='trach')::integer AS imv_cover_current_trach_airway_n,
          COUNT(*) FILTER (WHERE x.interval_source='current_vent_interval' AND x.airway_class='noninvasive_interface')::integer AS imv_cover_current_noninvasive_interface_n,
          COUNT(*) FILTER (WHERE x.interval_source='current_vent_interval' AND x.airway_class='unknown')::integer AS imv_cover_current_unknown_airway_n,
          COUNT(*) FILTER (WHERE x.interval_source='current_vent_interval' AND x.airway_class='other')::integer AS imv_cover_current_other_airway_n,
          LEFT(STRING_AGG(DISTINCT COALESCE(NULLIF(x.same_row_airwaytype,''),'[missing]'),' | ' ORDER BY COALESCE(NULLIF(x.same_row_airwaytype,''),'[missing]')) FILTER (WHERE x.interval_source='current_vent_interval'),4000) AS imv_cover_current_airway_labels,
          LEFT(STRING_AGG(DISTINCT COALESCE(NULLIF(x.same_row_airwaytype,''),'[missing]'),' | ' ORDER BY COALESCE(NULLIF(x.same_row_airwaytype,''),'[missing]')) FILTER (WHERE x.interval_source='prior_vent_interval'),4000) AS imv_cover_prior_same_row_airway_labels_qc,
          COUNT(*) FILTER (WHERE x.interval_source='current_vent_interval' AND x.airway_class='invasive_airway' AND x.record_offset_min<=t.cutoff_min)::integer AS imv_cover_current_invasive_airway_entered_by_cutoff_n,
          COUNT(*) FILTER (WHERE x.interval_source='current_vent_interval' AND x.airway_class='invasive_airway' AND x.record_offset_min>t.cutoff_min)::integer AS imv_cover_current_invasive_airway_late_n
   FROM (
     SELECT i.*,
       CASE
        WHEN i.same_row_airwaytype IN ('','unknown','not specified','n/a','na','none') THEN 'unknown'
        WHEN i.same_row_airwaytype ~ '(trach|tracheostomy|tracheotomy)' THEN 'trach'
        WHEN i.same_row_airwaytype ~ '(^|[^a-z])(oral ett|nasal ett|ett|endotracheal|double[- ]lumen tube|cricothyrotomy)([^a-z]|$)' THEN 'invasive_airway'
        WHEN i.same_row_airwaytype ~ '(mask|bipap|bi-pap|cpap|non[- ]?invasive|nasal cannula)' THEN 'noninvasive_interface'
        ELSE 'other' END AS airway_class
     FROM tmp_eicu_e_interval_record i
     WHERE i.patientunitstayid=t.patientunitstayid AND i.start_offset_min<=t.cutoff_min
       AND ((i.end_offset_min IS NOT NULL AND i.end_offset_min>=t.cutoff_min)
         OR (i.end_offset_min IS NULL AND i.start_offset_min>=t.cutoff_min-240))
   ) x
 ) iv ON TRUE
)
SELECT d.*,
       (d.imv_status=1 AND d.imv_source='respiratorycare_interval' AND d.imv_retrospective_corrob_any=0)::integer AS imv_fallback_unconfirmed_flag
FROM detail d;
CREATE UNIQUE INDEX tmp_eicu_e_v2_imv_audit_idx ON tmp_eicu_e_v2_imv_audit(patientunitstayid,cutoff_min);
ANALYZE tmp_eicu_e_v2_imv_audit;

-- ============================================================================
-- STEP 15G. S2 group counts, repeated in final landmark result.
-- Group is complete same-offset valid early pair (-12 to +6h), NOT acidosis.
-- This reproduces the index-cohort grouping for original Supplementary Table
-- S2. Denominators are full group sizes. Corrected evidence counts and legacy
-- counts allow the affected binary rows to be updated without another run.
-- No claim that these are verified treatment incidence. Do NOT sum repeated
-- counts over the 2112 final rows. Retain the original index-level data for
-- all other S2 characteristics.
-- ============================================================================
CREATE TEMP TABLE tmp_eicu_e_v2_s2 ON COMMIT PRESERVE ROWS AS
WITH grp AS (
 SELECT b.patientunitstayid,
        EXISTS (SELECT 1 FROM tmp_eicu_l24_abg_events a WHERE a.patientunitstayid=b.patientunitstayid AND a.offset_min BETWEEN -720 AND 360) AS has_paired_bg,
        s.in_landmark
 FROM tmp_eicu_l24_basic b JOIN tmp_eicu_e_v2_scope s USING(patientunitstayid)
), a AS (
 SELECT g.*,v.niv_legacy_any,v.niv_specific_chart_unconflicted_any,v.niv_treatment_validated_any,v.niv_documented_evidence_any,v.niv_both_sources_any,
        v.vaso_legacy_any,v.vaso_systemic_order_any,v.vaso_infusion_positive_any,v.vaso_infusion_positive_drugrate_any,v.vaso_documented_evidence_any,v.vaso_both_sources_any
 FROM grp g LEFT JOIN tmp_eicu_e_v2_corrected v ON v.patientunitstayid=g.patientunitstayid AND v.cutoff_min=360
)
SELECT COUNT(*)::integer AS s2_index_n,
       COUNT(*) FILTER (WHERE a.has_paired_bg)::integer AS s2_with_paired_bg_n,
       COUNT(*) FILTER (WHERE NOT a.has_paired_bg)::integer AS s2_without_paired_bg_n,
       (COUNT(*)-COUNT(*) FILTER (WHERE a.has_paired_bg)-COUNT(*) FILTER (WHERE NOT a.has_paired_bg))::integer AS s2_group_balance_qc,
       COUNT(*) FILTER (WHERE a.in_landmark=1)::integer AS s2_main_n,
       COUNT(*) FILTER (WHERE a.in_landmark=1 AND (a.niv_documented_evidence_any IS NULL OR a.vaso_documented_evidence_any IS NULL))::integer AS s2_main_corrected_6h_match_scope_qc,
       COUNT(*) FILTER (WHERE a.niv_documented_evidence_any IS NULL OR a.vaso_documented_evidence_any IS NULL)::integer AS s2_corrected_missing_any_n,
       (SELECT COUNT(*)::integer FROM tmp_eicu_e_long w JOIN tmp_eicu_e_v2_corrected v ON v.patientunitstayid=w.patientunitstayid AND v.cutoff_min=w.cutoff_min WHERE w.cutoff_min=360 AND w.niv_any IS DISTINCT FROM v.niv_legacy_any) AS s2_main_legacy_niv_mismatch_n,
       (SELECT COUNT(*)::integer FROM tmp_eicu_e_long w JOIN tmp_eicu_e_v2_corrected v ON v.patientunitstayid=w.patientunitstayid AND v.cutoff_min=w.cutoff_min WHERE w.cutoff_min=360 AND w.vasopressor_any IS DISTINCT FROM v.vaso_legacy_any) AS s2_main_legacy_vaso_mismatch_n,
       COUNT(*) FILTER (WHERE a.has_paired_bg AND a.niv_legacy_any=1)::integer AS s2_with_bg_niv_legacy_any_n,
       COUNT(*) FILTER (WHERE a.has_paired_bg AND a.niv_specific_chart_unconflicted_any=1)::integer AS s2_with_bg_niv_specific_chart_unconflicted_any_n,
       COUNT(*) FILTER (WHERE a.has_paired_bg AND a.niv_treatment_validated_any=1)::integer AS s2_with_bg_niv_treatment_validated_any_n,
       COUNT(*) FILTER (WHERE a.has_paired_bg AND a.niv_documented_evidence_any=1)::integer AS s2_with_bg_niv_documented_evidence_any_n,
       COUNT(*) FILTER (WHERE a.has_paired_bg AND a.niv_both_sources_any=1)::integer AS s2_with_bg_niv_both_sources_any_n,
       COUNT(*) FILTER (WHERE a.has_paired_bg AND a.vaso_legacy_any=1)::integer AS s2_with_bg_vaso_legacy_any_n,
       COUNT(*) FILTER (WHERE a.has_paired_bg AND a.vaso_systemic_order_any=1)::integer AS s2_with_bg_vaso_systemic_order_any_n,
       COUNT(*) FILTER (WHERE a.has_paired_bg AND a.vaso_infusion_positive_any=1)::integer AS s2_with_bg_vaso_infusion_positive_any_n,
       COUNT(*) FILTER (WHERE a.has_paired_bg AND a.vaso_infusion_positive_drugrate_any=1)::integer AS s2_with_bg_vaso_infusion_positive_drugrate_any_n,
       COUNT(*) FILTER (WHERE a.has_paired_bg AND a.vaso_documented_evidence_any=1)::integer AS s2_with_bg_vaso_documented_evidence_any_n,
       COUNT(*) FILTER (WHERE a.has_paired_bg AND a.vaso_both_sources_any=1)::integer AS s2_with_bg_vaso_both_sources_any_n,
       COUNT(*) FILTER (WHERE NOT a.has_paired_bg AND a.niv_legacy_any=1)::integer AS s2_without_bg_niv_legacy_any_n,
       COUNT(*) FILTER (WHERE NOT a.has_paired_bg AND a.niv_specific_chart_unconflicted_any=1)::integer AS s2_without_bg_niv_specific_chart_unconflicted_any_n,
       COUNT(*) FILTER (WHERE NOT a.has_paired_bg AND a.niv_treatment_validated_any=1)::integer AS s2_without_bg_niv_treatment_validated_any_n,
       COUNT(*) FILTER (WHERE NOT a.has_paired_bg AND a.niv_documented_evidence_any=1)::integer AS s2_without_bg_niv_documented_evidence_any_n,
       COUNT(*) FILTER (WHERE NOT a.has_paired_bg AND a.niv_both_sources_any=1)::integer AS s2_without_bg_niv_both_sources_any_n,
       COUNT(*) FILTER (WHERE NOT a.has_paired_bg AND a.vaso_legacy_any=1)::integer AS s2_without_bg_vaso_legacy_any_n,
       COUNT(*) FILTER (WHERE NOT a.has_paired_bg AND a.vaso_systemic_order_any=1)::integer AS s2_without_bg_vaso_systemic_order_any_n,
       COUNT(*) FILTER (WHERE NOT a.has_paired_bg AND a.vaso_infusion_positive_any=1)::integer AS s2_without_bg_vaso_infusion_positive_any_n,
       COUNT(*) FILTER (WHERE NOT a.has_paired_bg AND a.vaso_infusion_positive_drugrate_any=1)::integer AS s2_without_bg_vaso_infusion_positive_drugrate_any_n,
       COUNT(*) FILTER (WHERE NOT a.has_paired_bg AND a.vaso_documented_evidence_any=1)::integer AS s2_without_bg_vaso_documented_evidence_any_n,
       COUNT(*) FILTER (WHERE NOT a.has_paired_bg AND a.vaso_both_sources_any=1)::integer AS s2_without_bg_vaso_both_sources_any_n
FROM a;

-- STEP 16. Single final result, 2112 landmark rows; legacy and corrected
-- descriptors are explicitly separated. S2 aggregates repeated, read once.
SELECT
    c.uniquepid AS uniquepid,
    c.patienthealthsystemstayid AS patienthealthsystemstayid,
    c.patientunitstayid AS patientunitstayid,
    p.hospitalid AS hospitalid,
    v6.niv_documented_evidence_any AS niv_documented_evidence_any_0_6h,
    v6.vaso_documented_evidence_any AS vaso_documented_evidence_any_0_6h,
    v12.niv_documented_evidence_any AS niv_documented_evidence_any_0_12h,
    v12.vaso_documented_evidence_any AS vaso_documented_evidence_any_0_12h,
    v24.niv_documented_evidence_any AS niv_documented_evidence_any_0_24h,
    v24.vaso_documented_evidence_any AS vaso_documented_evidence_any_0_24h,
    w6.niv_any AS legacy_niv_any_0_6h,
    w6.vasopressor_any AS legacy_vasopressor_any_0_6h,
    w6.imv_status AS imv_status_6h,
    w12.imv_status AS imv_status_12h,
    w24.imv_status AS imv_status_24h,
    w12.gcs_last AS gcs_last_12h,
    w24.gcs_last AS gcs_last_24h,
    w12.gcs_offset_min AS gcs_offset_min_12h,
    w24.gcs_offset_min AS gcs_offset_min_24h,
    w12.imv_status::text || '->' || w24.imv_status::text AS imv_transition_12_24h,
    w24.imv_status-w12.imv_status AS imv_change_12_24h,
    w24.gcs_last-w12.gcs_last AS gcs_change_12_24h,
    w12.niv_any AS legacy_niv_any_0_12h,
    w24.niv_any AS legacy_niv_any_0_24h,
    w12.vasopressor_any AS legacy_vasopressor_any_0_12h,
    w24.vasopressor_any AS legacy_vasopressor_any_0_24h,
    c.hospital_death_flag AS hospital_death_flag_qc,
    CASE WHEN c.hospital_death_flag=1 AND c.hospitaldischargeoffset>1440 AND c.hospitaldischargeoffset<=1440+28*1440 THEN 1 ELSE 0 END::integer AS death_28d_after_landmark_qc,
    w6.imv_source AS imv_source_6h,
    w6.latest_support_state AS latest_support_state_6h,
    w6.latest_support_offset_min AS latest_support_offset_min_6h,
    w6.imv_no_direct_evidence AS imv_no_direct_evidence_6h,
    w6.imv_matching_interval_n AS imv_matching_interval_n_6h,
    w6.imv_recent_airway_n AS imv_recent_airway_n_6h,
    w6.resp_record_n AS resp_record_n_6h,
    w6.niv_record_n AS legacy_niv_record_n_6h,
    w6.niv_distinct_offset_n AS legacy_niv_distinct_offset_n_6h,
    w6.niv_first_offset AS legacy_niv_first_offset_6h,
    w6.niv_last_offset AS legacy_niv_last_offset_6h,
    w6.niv_inactive_or_empty_n AS legacy_niv_inactive_or_empty_n_6h,
    w6.niv_cpap_st_ambiguous_n AS legacy_niv_cpap_st_ambiguous_n_6h,
    w6.niv_explicit_candidate_any AS legacy_niv_explicit_candidate_any_6h,
    w6.niv_explicit_candidate_n AS legacy_niv_explicit_candidate_n_6h,
    w6.niv_token_not_original_n AS legacy_niv_token_not_original_n_6h,
    w6.niv_device_candidate_n AS legacy_niv_device_candidate_n_6h,
    w6.niv_entry_after_cutoff_n AS legacy_niv_entry_after_cutoff_n_6h,
    w6.niv_label_value_pairs AS legacy_niv_label_value_pairs_6h,
    w6.resp_rows_at_selected_offset_n AS resp_rows_at_selected_offset_n_6h,
    w6.resp_rows_at_selected_offset_entry_by_cutoff_n AS resp_rows_at_selected_offset_entry_by_cutoff_n_6h,
    w6.niv_state_evidence_any AS legacy_niv_state_evidence_any_6h,
    w6.niv_state_only_any AS legacy_niv_state_only_any_6h,
    w6.niv_state_only_n AS legacy_niv_state_only_n_6h,
    w6.niv_state_first_offset AS legacy_niv_state_first_offset_6h,
    w6.niv_state_last_offset AS legacy_niv_state_last_offset_6h,
    w6.niv_imv_same_offset_n AS legacy_niv_imv_same_offset_n_6h,
    w6.imv_chart_evidence_any AS imv_chart_evidence_any_6h,
    w6.imv_chart_first_offset AS imv_chart_first_offset_6h,
    w6.imv_chart_last_offset AS imv_chart_last_offset_6h,
    w6.imv_chart_offset_n AS imv_chart_offset_n_6h,
    w6.niv_then_imv_chart_sequence AS legacy_niv_then_imv_chart_sequence_6h,
    w6.first_niv_before_first_imv_chart AS first_niv_before_first_imv_chart_6h,
    w6.niv_recent_state_at_cutoff AS legacy_niv_recent_state_at_cutoff_6h,
    w6.treatment_record_n AS treatment_record_n_6h,
    w6.niv_treatment_candidate_any AS legacy_niv_treatment_candidate_any_6h,
    w6.niv_treatment_candidate_paths AS legacy_niv_treatment_candidate_paths_6h,
    w6.imv_treatment_candidate_any AS imv_treatment_candidate_any_6h,
    w6.vent_interval_window_evidence_any AS vent_interval_window_evidence_any_6h,
    w6.vent_interval_window_n AS vent_interval_window_n_6h,
    w6.vent_interval_matching_cutoff_n AS vent_interval_matching_cutoff_n_6h,
    w6.vent_interval_matching_entered_by_cutoff_n AS vent_interval_matching_entered_by_cutoff_n_6h,
    w6.vent_interval_matching_entered_late_n AS vent_interval_matching_entered_late_n_6h,
    w6.vent_interval_matching_entry_unknown_n AS vent_interval_matching_entry_unknown_n_6h,
    w6.vent_interval_start_min AS vent_interval_start_min_6h,
    w6.invasive_airway_any AS invasive_airway_any_6h,
    w6.invasive_airway_n AS invasive_airway_n_6h,
    w6.airway_types AS airway_types_6h,
    w6.imv_any_source_evidence AS imv_any_source_evidence_6h,
    w6.vasopressor_medication_any AS legacy_vasopressor_medication_any_6h,
    w6.vasopressor_medication_n AS legacy_vasopressor_medication_n_6h,
    w6.vasopressor_medication_noncancelled_any AS legacy_vasopressor_medication_noncancelled_any_6h,
    w6.vasopressor_medication_cancelled_n AS legacy_vasopressor_medication_cancelled_n_6h,
    w6.vasopressor_medication_unknown_cancel_n AS legacy_vasopressor_medication_unknown_cancel_n_6h,
    w6.vasopressor_medication_invalid_interval_n AS legacy_vasopressor_medication_invalid_interval_n_6h,
    w6.vasopressor_medication_order_late_n AS legacy_vasopressor_medication_order_late_n_6h,
    w6.vasopressor_medication_unmapped_name_n AS legacy_vasopressor_medication_unmapped_name_n_6h,
    w6.vasopressor_medication_names AS legacy_vasopressor_medication_names_6h,
    w6.vasopressor_infusion_any AS legacy_vasopressor_infusion_any_6h,
    w6.vasopressor_infusion_record_n AS legacy_vasopressor_infusion_record_n_6h,
    w6.vasopressor_positive_rate_any AS legacy_vasopressor_positive_rate_any_6h,
    w6.vasopressor_positive_drugrate_any AS legacy_vasopressor_positive_drugrate_any_6h,
    w6.vasopressor_pump_only_positive_n AS legacy_vasopressor_pump_only_positive_n_6h,
    w6.vasopressor_stop_or_zero_n AS legacy_vasopressor_stop_or_zero_n_6h,
    w6.vasopressor_unknown_rate_n AS legacy_vasopressor_unknown_rate_n_6h,
    w6.vasopressor_positive_stop_conflict_n AS legacy_vasopressor_positive_stop_conflict_n_6h,
    w6.vasopressor_name_positive_any AS legacy_vasopressor_name_positive_any_6h,
    w6.vasopressor_infusion_names AS legacy_vasopressor_infusion_names_6h,
    w6.norepinephrine_positive_rate_any AS legacy_norepinephrine_positive_rate_any_6h,
    w6.epinephrine_positive_rate_any AS legacy_epinephrine_positive_rate_any_6h,
    w6.phenylephrine_positive_rate_any AS legacy_phenylephrine_positive_rate_any_6h,
    w6.vasopressin_positive_rate_any AS legacy_vasopressin_positive_rate_any_6h,
    w6.dopamine_positive_rate_any AS legacy_dopamine_positive_rate_any_6h,
    w6.vasopressor_stricter_documented_any AS legacy_vasopressor_stricter_documented_any_6h,
    w12.gcs_source AS gcs_source_12h,
    w12.imv_source AS imv_source_12h,
    w12.latest_support_state AS latest_support_state_12h,
    w12.latest_support_offset_min AS latest_support_offset_min_12h,
    w12.imv_at_gcs AS imv_at_gcs_12h,
    w12.imv_at_gcs_source AS imv_at_gcs_source_12h,
    w12.imv_no_direct_evidence AS imv_no_direct_evidence_12h,
    w12.imv_matching_interval_n AS imv_matching_interval_n_12h,
    w12.imv_recent_airway_n AS imv_recent_airway_n_12h,
    w12.resp_record_n AS resp_record_n_12h,
    w12.niv_record_n AS legacy_niv_record_n_12h,
    w12.niv_distinct_offset_n AS legacy_niv_distinct_offset_n_12h,
    w12.niv_first_offset AS legacy_niv_first_offset_12h,
    w12.niv_last_offset AS legacy_niv_last_offset_12h,
    w12.niv_inactive_or_empty_n AS legacy_niv_inactive_or_empty_n_12h,
    w12.niv_cpap_st_ambiguous_n AS legacy_niv_cpap_st_ambiguous_n_12h,
    w12.niv_explicit_candidate_any AS legacy_niv_explicit_candidate_any_12h,
    w12.niv_explicit_candidate_n AS legacy_niv_explicit_candidate_n_12h,
    w12.niv_token_not_original_n AS legacy_niv_token_not_original_n_12h,
    w12.niv_device_candidate_n AS legacy_niv_device_candidate_n_12h,
    w12.niv_entry_after_cutoff_n AS legacy_niv_entry_after_cutoff_n_12h,
    w12.niv_label_value_pairs AS legacy_niv_label_value_pairs_12h,
    w12.resp_rows_at_selected_offset_n AS resp_rows_at_selected_offset_n_12h,
    w12.resp_rows_at_selected_offset_entry_by_cutoff_n AS resp_rows_at_selected_offset_entry_by_cutoff_n_12h,
    w12.niv_state_evidence_any AS legacy_niv_state_evidence_any_12h,
    w12.niv_state_only_any AS legacy_niv_state_only_any_12h,
    w12.niv_state_only_n AS legacy_niv_state_only_n_12h,
    w12.niv_state_first_offset AS legacy_niv_state_first_offset_12h,
    w12.niv_state_last_offset AS legacy_niv_state_last_offset_12h,
    w12.niv_imv_same_offset_n AS legacy_niv_imv_same_offset_n_12h,
    w12.imv_chart_evidence_any AS imv_chart_evidence_any_12h,
    w12.imv_chart_first_offset AS imv_chart_first_offset_12h,
    w12.imv_chart_last_offset AS imv_chart_last_offset_12h,
    w12.imv_chart_offset_n AS imv_chart_offset_n_12h,
    w12.niv_then_imv_chart_sequence AS legacy_niv_then_imv_chart_sequence_12h,
    w12.first_niv_before_first_imv_chart AS first_niv_before_first_imv_chart_12h,
    w12.niv_recent_state_at_cutoff AS legacy_niv_recent_state_at_cutoff_12h,
    w12.treatment_record_n AS treatment_record_n_12h,
    w12.niv_treatment_candidate_any AS legacy_niv_treatment_candidate_any_12h,
    w12.niv_treatment_candidate_paths AS legacy_niv_treatment_candidate_paths_12h,
    w12.imv_treatment_candidate_any AS imv_treatment_candidate_any_12h,
    w12.vent_interval_window_evidence_any AS vent_interval_window_evidence_any_12h,
    w12.vent_interval_window_n AS vent_interval_window_n_12h,
    w12.vent_interval_matching_cutoff_n AS vent_interval_matching_cutoff_n_12h,
    w12.vent_interval_matching_entered_by_cutoff_n AS vent_interval_matching_entered_by_cutoff_n_12h,
    w12.vent_interval_matching_entered_late_n AS vent_interval_matching_entered_late_n_12h,
    w12.vent_interval_matching_entry_unknown_n AS vent_interval_matching_entry_unknown_n_12h,
    w12.vent_interval_start_min AS vent_interval_start_min_12h,
    w12.invasive_airway_any AS invasive_airway_any_12h,
    w12.invasive_airway_n AS invasive_airway_n_12h,
    w12.airway_types AS airway_types_12h,
    w12.imv_any_source_evidence AS imv_any_source_evidence_12h,
    w12.vasopressor_medication_any AS legacy_vasopressor_medication_any_12h,
    w12.vasopressor_medication_n AS legacy_vasopressor_medication_n_12h,
    w12.vasopressor_medication_noncancelled_any AS legacy_vasopressor_medication_noncancelled_any_12h,
    w12.vasopressor_medication_cancelled_n AS legacy_vasopressor_medication_cancelled_n_12h,
    w12.vasopressor_medication_unknown_cancel_n AS legacy_vasopressor_medication_unknown_cancel_n_12h,
    w12.vasopressor_medication_invalid_interval_n AS legacy_vasopressor_medication_invalid_interval_n_12h,
    w12.vasopressor_medication_order_late_n AS legacy_vasopressor_medication_order_late_n_12h,
    w12.vasopressor_medication_unmapped_name_n AS legacy_vasopressor_medication_unmapped_name_n_12h,
    w12.vasopressor_medication_names AS legacy_vasopressor_medication_names_12h,
    w12.sedative_order_any AS sedative_order_any_12h,
    w12.sedative_or_fentanyl_order_any AS sedative_or_fentanyl_order_any_12h,
    w12.sedative_or_fentanyl_continuous_order_any AS sedative_or_fentanyl_continuous_order_any_12h,
    w12.sedative_order_names AS sedative_order_names_12h,
    w12.vasopressor_infusion_any AS legacy_vasopressor_infusion_any_12h,
    w12.vasopressor_infusion_record_n AS legacy_vasopressor_infusion_record_n_12h,
    w12.vasopressor_positive_rate_any AS legacy_vasopressor_positive_rate_any_12h,
    w12.vasopressor_positive_drugrate_any AS legacy_vasopressor_positive_drugrate_any_12h,
    w12.vasopressor_pump_only_positive_n AS legacy_vasopressor_pump_only_positive_n_12h,
    w12.vasopressor_stop_or_zero_n AS legacy_vasopressor_stop_or_zero_n_12h,
    w12.vasopressor_unknown_rate_n AS legacy_vasopressor_unknown_rate_n_12h,
    w12.vasopressor_positive_stop_conflict_n AS legacy_vasopressor_positive_stop_conflict_n_12h,
    w12.vasopressor_name_positive_any AS legacy_vasopressor_name_positive_any_12h,
    w12.vasopressor_infusion_names AS legacy_vasopressor_infusion_names_12h,
    w12.sedative_infusion_record_any AS sedative_infusion_record_any_12h,
    w12.sedative_positive_rate_any AS sedative_positive_rate_any_12h,
    w12.sedative_or_fentanyl_infusion_record_any AS sedative_or_fentanyl_infusion_record_any_12h,
    w12.sedative_or_fentanyl_positive_rate_any AS sedative_or_fentanyl_positive_rate_any_12h,
    w12.sedative_or_fentanyl_positive_drugrate_any AS sedative_or_fentanyl_positive_drugrate_any_12h,
    w12.sedative_or_fentanyl_pump_only_positive_n AS sedative_or_fentanyl_pump_only_positive_n_12h,
    w12.sedative_or_fentanyl_unknown_rate_n AS sedative_or_fentanyl_unknown_rate_n_12h,
    w12.sedative_or_fentanyl_stop_or_zero_n AS sedative_or_fentanyl_stop_or_zero_n_12h,
    w12.sedative_infusion_names AS sedative_infusion_names_12h,
    w12.norepinephrine_positive_rate_any AS legacy_norepinephrine_positive_rate_any_12h,
    w12.epinephrine_positive_rate_any AS legacy_epinephrine_positive_rate_any_12h,
    w12.phenylephrine_positive_rate_any AS legacy_phenylephrine_positive_rate_any_12h,
    w12.vasopressin_positive_rate_any AS legacy_vasopressin_positive_rate_any_12h,
    w12.dopamine_positive_rate_any AS legacy_dopamine_positive_rate_any_12h,
    w12.propofol_positive_rate_any AS propofol_positive_rate_any_12h,
    w12.dexmedetomidine_positive_rate_any AS dexmedetomidine_positive_rate_any_12h,
    w12.midazolam_positive_rate_any AS midazolam_positive_rate_any_12h,
    w12.fentanyl_positive_rate_any AS fentanyl_positive_rate_any_12h,
    w12.vasopressor_stricter_documented_any AS legacy_vasopressor_stricter_documented_any_12h,
    w12.gcs_sed_positive_exact AS gcs_sed_positive_exact_12h,
    w12.gcs_sed_or_fent_positive_exact AS gcs_sed_or_fent_positive_exact_12h,
    w12.gcs_sed_positive_prior2h AS gcs_sed_positive_prior2h_12h,
    w12.gcs_sed_or_fent_positive_prior2h AS gcs_sed_or_fent_positive_prior2h_12h,
    w12.gcs_sed_or_fent_any_record_prior2h AS gcs_sed_or_fent_any_record_prior2h_12h,
    w12.gcs_sed_or_fent_conflict_prior2h_n AS gcs_sed_or_fent_conflict_prior2h_n_12h,
    w12.gcs_sed_latest2h_positive_proxy AS gcs_sed_latest2h_positive_proxy_12h,
    w12.gcs_sed_or_fent_latest2h_positive_proxy AS gcs_sed_or_fent_latest2h_positive_proxy_12h,
    w12.gcs_sed_or_fent_latest2h_no_positive_n AS gcs_sed_or_fent_latest2h_no_positive_n_12h,
    w12.gcs_sed_or_fent_latest2h_agents AS gcs_sed_or_fent_latest2h_agents_12h,
    w12.gcs_sed_or_fent_order_prior2h AS gcs_sed_or_fent_order_prior2h_12h,
    w12.gcs_sed_or_fent_order_known_overlap_at_gcs AS gcs_sed_or_fent_order_known_overlap_at_gcs_12h,
    w12.lactate_candidate_raw_n AS lactate_candidate_raw_n_m6_12h,
    w12.lactate_canonical_raw_n AS lactate_canonical_raw_n_m6_12h,
    w12.lactate_valid_row_n AS lactate_valid_row_n_m6_12h,
    w12.lactate_canonical_unknown_or_conflict_unit_n AS lactate_canonical_unknown_or_conflict_unit_n_m6_12h,
    w12.lactate_canonical_unit_conflict_n AS lactate_canonical_unit_conflict_n_m6_12h,
    w12.lactate_canonical_both_unit_empty_n AS lactate_canonical_both_unit_empty_n_m6_12h,
    w12.lactate_canonical_nonpositive_or_invalid_n AS lactate_canonical_nonpositive_or_invalid_n_m6_12h,
    w12.lactate_gt30_n AS lactate_gt30_n_m6_12h,
    w12.lactate_valid_revised_after_cutoff_n AS lactate_valid_revised_after_cutoff_n_m6_12h,
    w12.lactate_valid_missing_revised_offset_n AS lactate_valid_missing_revised_offset_n_m6_12h,
    w12.lactate_candidate_names_units AS lactate_candidate_names_units_m6_12h,
    w12.lactate_valid_n AS lactate_valid_n_m6_12h,
    w12.lactate_available AS lactate_available_m6_12h,
    w12.lactate_max AS lactate_max_m6_12h,
    w12.lactate_last_offset AS lactate_last_offset_m6_12h,
    w12.lactate_last AS lactate_last_m6_12h,
    w12.lactate_last_revised_offset AS lactate_last_revised_offset_m6_12h,
    w12.lactate_revised_by_cutoff_available AS lactate_revised_by_cutoff_available_m6_12h,
    w12.lactate_revised_by_cutoff_last AS lactate_revised_by_cutoff_last_m6_12h,
    w24.gcs_source AS gcs_source_24h,
    w24.imv_source AS imv_source_24h,
    w24.latest_support_state AS latest_support_state_24h,
    w24.latest_support_offset_min AS latest_support_offset_min_24h,
    w24.imv_at_gcs AS imv_at_gcs_24h,
    w24.imv_at_gcs_source AS imv_at_gcs_source_24h,
    w24.imv_no_direct_evidence AS imv_no_direct_evidence_24h,
    w24.imv_matching_interval_n AS imv_matching_interval_n_24h,
    w24.imv_recent_airway_n AS imv_recent_airway_n_24h,
    w24.resp_record_n AS resp_record_n_24h,
    w24.niv_record_n AS legacy_niv_record_n_24h,
    w24.niv_distinct_offset_n AS legacy_niv_distinct_offset_n_24h,
    w24.niv_first_offset AS legacy_niv_first_offset_24h,
    w24.niv_last_offset AS legacy_niv_last_offset_24h,
    w24.niv_inactive_or_empty_n AS legacy_niv_inactive_or_empty_n_24h,
    w24.niv_cpap_st_ambiguous_n AS legacy_niv_cpap_st_ambiguous_n_24h,
    w24.niv_explicit_candidate_any AS legacy_niv_explicit_candidate_any_24h,
    w24.niv_explicit_candidate_n AS legacy_niv_explicit_candidate_n_24h,
    w24.niv_token_not_original_n AS legacy_niv_token_not_original_n_24h,
    w24.niv_device_candidate_n AS legacy_niv_device_candidate_n_24h,
    w24.niv_entry_after_cutoff_n AS legacy_niv_entry_after_cutoff_n_24h,
    w24.niv_label_value_pairs AS legacy_niv_label_value_pairs_24h,
    w24.resp_rows_at_selected_offset_n AS resp_rows_at_selected_offset_n_24h,
    w24.resp_rows_at_selected_offset_entry_by_cutoff_n AS resp_rows_at_selected_offset_entry_by_cutoff_n_24h,
    w24.niv_state_evidence_any AS legacy_niv_state_evidence_any_24h,
    w24.niv_state_only_any AS legacy_niv_state_only_any_24h,
    w24.niv_state_only_n AS legacy_niv_state_only_n_24h,
    w24.niv_state_first_offset AS legacy_niv_state_first_offset_24h,
    w24.niv_state_last_offset AS legacy_niv_state_last_offset_24h,
    w24.niv_imv_same_offset_n AS legacy_niv_imv_same_offset_n_24h,
    w24.imv_chart_evidence_any AS imv_chart_evidence_any_24h,
    w24.imv_chart_first_offset AS imv_chart_first_offset_24h,
    w24.imv_chart_last_offset AS imv_chart_last_offset_24h,
    w24.imv_chart_offset_n AS imv_chart_offset_n_24h,
    w24.niv_then_imv_chart_sequence AS legacy_niv_then_imv_chart_sequence_24h,
    w24.first_niv_before_first_imv_chart AS first_niv_before_first_imv_chart_24h,
    w24.niv_recent_state_at_cutoff AS legacy_niv_recent_state_at_cutoff_24h,
    w24.treatment_record_n AS treatment_record_n_24h,
    w24.niv_treatment_candidate_any AS legacy_niv_treatment_candidate_any_24h,
    w24.niv_treatment_candidate_paths AS legacy_niv_treatment_candidate_paths_24h,
    w24.imv_treatment_candidate_any AS imv_treatment_candidate_any_24h,
    w24.vent_interval_window_evidence_any AS vent_interval_window_evidence_any_24h,
    w24.vent_interval_window_n AS vent_interval_window_n_24h,
    w24.vent_interval_matching_cutoff_n AS vent_interval_matching_cutoff_n_24h,
    w24.vent_interval_matching_entered_by_cutoff_n AS vent_interval_matching_entered_by_cutoff_n_24h,
    w24.vent_interval_matching_entered_late_n AS vent_interval_matching_entered_late_n_24h,
    w24.vent_interval_matching_entry_unknown_n AS vent_interval_matching_entry_unknown_n_24h,
    w24.vent_interval_start_min AS vent_interval_start_min_24h,
    w24.invasive_airway_any AS invasive_airway_any_24h,
    w24.invasive_airway_n AS invasive_airway_n_24h,
    w24.airway_types AS airway_types_24h,
    w24.imv_any_source_evidence AS imv_any_source_evidence_24h,
    w24.vasopressor_medication_any AS legacy_vasopressor_medication_any_24h,
    w24.vasopressor_medication_n AS legacy_vasopressor_medication_n_24h,
    w24.vasopressor_medication_noncancelled_any AS legacy_vasopressor_medication_noncancelled_any_24h,
    w24.vasopressor_medication_cancelled_n AS legacy_vasopressor_medication_cancelled_n_24h,
    w24.vasopressor_medication_unknown_cancel_n AS legacy_vasopressor_medication_unknown_cancel_n_24h,
    w24.vasopressor_medication_invalid_interval_n AS legacy_vasopressor_medication_invalid_interval_n_24h,
    w24.vasopressor_medication_order_late_n AS legacy_vasopressor_medication_order_late_n_24h,
    w24.vasopressor_medication_unmapped_name_n AS legacy_vasopressor_medication_unmapped_name_n_24h,
    w24.vasopressor_medication_names AS legacy_vasopressor_medication_names_24h,
    w24.sedative_order_any AS sedative_order_any_24h,
    w24.sedative_or_fentanyl_order_any AS sedative_or_fentanyl_order_any_24h,
    w24.sedative_or_fentanyl_continuous_order_any AS sedative_or_fentanyl_continuous_order_any_24h,
    w24.sedative_order_names AS sedative_order_names_24h,
    w24.vasopressor_infusion_any AS legacy_vasopressor_infusion_any_24h,
    w24.vasopressor_infusion_record_n AS legacy_vasopressor_infusion_record_n_24h,
    w24.vasopressor_positive_rate_any AS legacy_vasopressor_positive_rate_any_24h,
    w24.vasopressor_positive_drugrate_any AS legacy_vasopressor_positive_drugrate_any_24h,
    w24.vasopressor_pump_only_positive_n AS legacy_vasopressor_pump_only_positive_n_24h,
    w24.vasopressor_stop_or_zero_n AS legacy_vasopressor_stop_or_zero_n_24h,
    w24.vasopressor_unknown_rate_n AS legacy_vasopressor_unknown_rate_n_24h,
    w24.vasopressor_positive_stop_conflict_n AS legacy_vasopressor_positive_stop_conflict_n_24h,
    w24.vasopressor_name_positive_any AS legacy_vasopressor_name_positive_any_24h,
    w24.vasopressor_infusion_names AS legacy_vasopressor_infusion_names_24h,
    w24.sedative_infusion_record_any AS sedative_infusion_record_any_24h,
    w24.sedative_positive_rate_any AS sedative_positive_rate_any_24h,
    w24.sedative_or_fentanyl_infusion_record_any AS sedative_or_fentanyl_infusion_record_any_24h,
    w24.sedative_or_fentanyl_positive_rate_any AS sedative_or_fentanyl_positive_rate_any_24h,
    w24.sedative_or_fentanyl_positive_drugrate_any AS sedative_or_fentanyl_positive_drugrate_any_24h,
    w24.sedative_or_fentanyl_pump_only_positive_n AS sedative_or_fentanyl_pump_only_positive_n_24h,
    w24.sedative_or_fentanyl_unknown_rate_n AS sedative_or_fentanyl_unknown_rate_n_24h,
    w24.sedative_or_fentanyl_stop_or_zero_n AS sedative_or_fentanyl_stop_or_zero_n_24h,
    w24.sedative_infusion_names AS sedative_infusion_names_24h,
    w24.norepinephrine_positive_rate_any AS legacy_norepinephrine_positive_rate_any_24h,
    w24.epinephrine_positive_rate_any AS legacy_epinephrine_positive_rate_any_24h,
    w24.phenylephrine_positive_rate_any AS legacy_phenylephrine_positive_rate_any_24h,
    w24.vasopressin_positive_rate_any AS legacy_vasopressin_positive_rate_any_24h,
    w24.dopamine_positive_rate_any AS legacy_dopamine_positive_rate_any_24h,
    w24.propofol_positive_rate_any AS propofol_positive_rate_any_24h,
    w24.dexmedetomidine_positive_rate_any AS dexmedetomidine_positive_rate_any_24h,
    w24.midazolam_positive_rate_any AS midazolam_positive_rate_any_24h,
    w24.fentanyl_positive_rate_any AS fentanyl_positive_rate_any_24h,
    w24.vasopressor_stricter_documented_any AS legacy_vasopressor_stricter_documented_any_24h,
    w24.gcs_sed_positive_exact AS gcs_sed_positive_exact_24h,
    w24.gcs_sed_or_fent_positive_exact AS gcs_sed_or_fent_positive_exact_24h,
    w24.gcs_sed_positive_prior2h AS gcs_sed_positive_prior2h_24h,
    w24.gcs_sed_or_fent_positive_prior2h AS gcs_sed_or_fent_positive_prior2h_24h,
    w24.gcs_sed_or_fent_any_record_prior2h AS gcs_sed_or_fent_any_record_prior2h_24h,
    w24.gcs_sed_or_fent_conflict_prior2h_n AS gcs_sed_or_fent_conflict_prior2h_n_24h,
    w24.gcs_sed_latest2h_positive_proxy AS gcs_sed_latest2h_positive_proxy_24h,
    w24.gcs_sed_or_fent_latest2h_positive_proxy AS gcs_sed_or_fent_latest2h_positive_proxy_24h,
    w24.gcs_sed_or_fent_latest2h_no_positive_n AS gcs_sed_or_fent_latest2h_no_positive_n_24h,
    w24.gcs_sed_or_fent_latest2h_agents AS gcs_sed_or_fent_latest2h_agents_24h,
    w24.gcs_sed_or_fent_order_prior2h AS gcs_sed_or_fent_order_prior2h_24h,
    w24.gcs_sed_or_fent_order_known_overlap_at_gcs AS gcs_sed_or_fent_order_known_overlap_at_gcs_24h,
    w24.lactate_candidate_raw_n AS lactate_candidate_raw_n_m6_24h,
    w24.lactate_canonical_raw_n AS lactate_canonical_raw_n_m6_24h,
    w24.lactate_valid_row_n AS lactate_valid_row_n_m6_24h,
    w24.lactate_canonical_unknown_or_conflict_unit_n AS lactate_canonical_unknown_or_conflict_unit_n_m6_24h,
    w24.lactate_canonical_unit_conflict_n AS lactate_canonical_unit_conflict_n_m6_24h,
    w24.lactate_canonical_both_unit_empty_n AS lactate_canonical_both_unit_empty_n_m6_24h,
    w24.lactate_canonical_nonpositive_or_invalid_n AS lactate_canonical_nonpositive_or_invalid_n_m6_24h,
    w24.lactate_gt30_n AS lactate_gt30_n_m6_24h,
    w24.lactate_valid_revised_after_cutoff_n AS lactate_valid_revised_after_cutoff_n_m6_24h,
    w24.lactate_valid_missing_revised_offset_n AS lactate_valid_missing_revised_offset_n_m6_24h,
    w24.lactate_candidate_names_units AS lactate_candidate_names_units_m6_24h,
    w24.lactate_valid_n AS lactate_valid_n_m6_24h,
    w24.lactate_available AS lactate_available_m6_24h,
    w24.lactate_max AS lactate_max_m6_24h,
    w24.lactate_last_offset AS lactate_last_offset_m6_24h,
    w24.lactate_last AS lactate_last_m6_24h,
    w24.lactate_last_revised_offset AS lactate_last_revised_offset_m6_24h,
    w24.lactate_revised_by_cutoff_available AS lactate_revised_by_cutoff_available_m6_24h,
    w24.lactate_revised_by_cutoff_last AS lactate_revised_by_cutoff_last_m6_24h,
    (w12.imv_status=1 AND w12.imv_source='respiratorycare_interval' AND w12.vent_interval_matching_entered_by_cutoff_n=0 AND w12.vent_interval_matching_entered_late_n>0 AND w12.vent_interval_matching_entry_unknown_n=0)::integer AS imv_interval_fallback_only_late_documentation_12h,
    (w12.niv_any=1 AND w12.niv_state_evidence_any=0)::integer AS legacy_niv_broad_only_vs_state_12h,
    (w12.niv_any=0 AND w12.niv_state_evidence_any=1)::integer AS legacy_niv_state_only_vs_broad_12h,
    (w24.imv_status=1 AND w24.imv_source='respiratorycare_interval' AND w24.vent_interval_matching_entered_by_cutoff_n=0 AND w24.vent_interval_matching_entered_late_n>0 AND w24.vent_interval_matching_entry_unknown_n=0)::integer AS imv_interval_fallback_only_late_documentation_24h,
    (w24.niv_any=1 AND w24.niv_state_evidence_any=0)::integer AS legacy_niv_broad_only_vs_state_24h,
    (w24.niv_any=0 AND w24.niv_state_evidence_any=1)::integer AS legacy_niv_state_only_vs_broad_24h,
    (w6.niv_any=1 AND w6.niv_state_evidence_any=0)::integer AS legacy_niv_broad_only_vs_state_6h,
    (w6.niv_any=0 AND w6.niv_state_evidence_any=1)::integer AS legacy_niv_state_only_vs_broad_6h,
    (w12.lactate_available>w24.lactate_available)::integer AS lactate_monotonic_availability_qc,
    w6.medication_source_overlap_n AS medication_source_overlap_n_6h,
    w6.infusion_source_record_n AS infusion_source_record_n_6h,
    w6.vasopressor_positive_rate_including_conflicts_any AS legacy_vasopressor_positive_rate_including_conflicts_any_6h,
    w6.entryrestricted_latest_support_state AS entryrestricted_latest_support_state_6h,
    w6.entryrestricted_latest_support_offset_min AS entryrestricted_latest_support_offset_min_6h,
    w6.imv_entryrestricted_status_proxy AS imv_entryrestricted_status_proxy_6h,
    w6.imv_entryrestricted_source AS imv_entryrestricted_source_6h,
    w6.entryrestricted_recent_airway_n AS entryrestricted_recent_airway_n_6h,
    (w6.imv_entryrestricted_status_proxy<>w6.imv_status)::integer AS imv_entryrestricted_difference_6h,
    w12.medication_source_overlap_n AS medication_source_overlap_n_12h,
    w12.infusion_source_record_n AS infusion_source_record_n_12h,
    w12.vasopressor_positive_rate_including_conflicts_any AS legacy_vasopressor_positive_rate_including_conflicts_any_12h,
    w12.sedative_or_fentanyl_positive_including_conflicts_any AS sedative_or_fentanyl_positive_including_conflicts_any_12h,
    w12.entryrestricted_latest_support_state AS entryrestricted_latest_support_state_12h,
    w12.entryrestricted_latest_support_offset_min AS entryrestricted_latest_support_offset_min_12h,
    w12.imv_entryrestricted_status_proxy AS imv_entryrestricted_status_proxy_12h,
    w12.imv_entryrestricted_source AS imv_entryrestricted_source_12h,
    w12.entryrestricted_recent_airway_n AS entryrestricted_recent_airway_n_12h,
    (w12.imv_entryrestricted_status_proxy<>w12.imv_status)::integer AS imv_entryrestricted_difference_12h,
    w24.medication_source_overlap_n AS medication_source_overlap_n_24h,
    w24.infusion_source_record_n AS infusion_source_record_n_24h,
    w24.vasopressor_positive_rate_including_conflicts_any AS legacy_vasopressor_positive_rate_including_conflicts_any_24h,
    w24.sedative_or_fentanyl_positive_including_conflicts_any AS sedative_or_fentanyl_positive_including_conflicts_any_24h,
    w24.entryrestricted_latest_support_state AS entryrestricted_latest_support_state_24h,
    w24.entryrestricted_latest_support_offset_min AS entryrestricted_latest_support_offset_min_24h,
    w24.imv_entryrestricted_status_proxy AS imv_entryrestricted_status_proxy_24h,
    w24.imv_entryrestricted_source AS imv_entryrestricted_source_24h,
    w24.entryrestricted_recent_airway_n AS entryrestricted_recent_airway_n_24h,
    (w24.imv_entryrestricted_status_proxy<>w24.imv_status)::integer AS imv_entryrestricted_difference_24h,
    w12.lactate_canonical_positive_raw_n AS lactate_canonical_positive_raw_n_m6_12h,
    w12.lactate_canonical_positive_raw_max_unvalidated_unit AS lactate_raw_max_unit_unvalidated_m6_12h,
    w12.lactate_canonical_positive_raw_last_unvalidated_unit AS lactate_raw_last_unit_unvalidated_m6_12h,
    w12.lactate_candidate_local_ids AS lactate_candidate_local_ids_m6_12h,
    w24.lactate_canonical_positive_raw_n AS lactate_canonical_positive_raw_n_m6_24h,
    w24.lactate_canonical_positive_raw_max_unvalidated_unit AS lactate_raw_max_unit_unvalidated_m6_24h,
    w24.lactate_canonical_positive_raw_last_unvalidated_unit AS lactate_raw_last_unit_unvalidated_m6_24h,
    w24.lactate_candidate_local_ids AS lactate_candidate_local_ids_m6_24h,
    v6.niv_specific_chart_any AS niv_specific_chart_any_0_6h,
    v6.niv_specific_chart_unconflicted_any AS niv_specific_chart_unconflicted_any_0_6h,
    v6.niv_specific_chart_conflict_n AS niv_specific_chart_conflict_n_0_6h,
    v6.niv_specific_chart_n AS niv_specific_chart_n_0_6h,
    v6.niv_specific_chart_labels AS niv_specific_chart_labels_0_6h,
    v6.niv_treatment_validated_any AS niv_treatment_validated_any_0_6h,
    v6.niv_treatment_validated_paths AS niv_treatment_validated_paths_0_6h,
    v6.niv_treatment_other_candidate_paths AS niv_treatment_other_candidate_paths_0_6h,
    v6.niv_both_sources_any AS niv_both_sources_any_0_6h,
    v6.niv_legacy_any AS niv_legacy_any_0_6h,
    v6.niv_legacy_only_any AS niv_legacy_only_any_0_6h,
    v6.niv_new_only_any AS niv_new_only_any_0_6h,
    v6.vaso_name_order_any AS vaso_name_order_any_0_6h,
    v6.vaso_systemic_order_any AS vaso_systemic_order_any_0_6h,
    v6.vaso_order_uncertain_route_any AS vaso_order_uncertain_route_any_0_6h,
    v6.vaso_order_excluded_local_n AS vaso_order_excluded_local_n_0_6h,
    v6.vaso_order_cancelled_or_unknown_n AS vaso_order_cancelled_or_unknown_n_0_6h,
    v6.vaso_order_unmapped_legacy_n AS vaso_order_unmapped_legacy_n_0_6h,
    v6.vaso_order_unmapped_legacy_names AS vaso_order_unmapped_legacy_names_0_6h,
    v6.vaso_order_eligible_names AS vaso_order_eligible_names_0_6h,
    v6.vaso_order_route_labels AS vaso_order_route_labels_0_6h,
    v6.vaso_order_late_n AS vaso_order_late_n_0_6h,
    v6.vaso_infusion_agent_record_any AS vaso_infusion_agent_record_any_0_6h,
    v6.vaso_infusion_positive_any AS vaso_infusion_positive_any_0_6h,
    v6.vaso_infusion_positive_drugrate_any AS vaso_infusion_positive_drugrate_any_0_6h,
    v6.vaso_infusion_pump_only_any AS vaso_infusion_pump_only_any_0_6h,
    v6.vaso_infusion_conflict_n AS vaso_infusion_conflict_n_0_6h,
    v6.vaso_infusion_eligible_names AS vaso_infusion_eligible_names_0_6h,
    v6.vaso_infusion_excluded_volume_or_local_n AS vaso_infusion_excluded_volume_or_local_n_0_6h,
    v6.vaso_infusion_excluded_names AS vaso_infusion_excluded_names_0_6h,
    v6.vaso_both_sources_any AS vaso_both_sources_any_0_6h,
    v6.vaso_legacy_any AS vaso_legacy_any_0_6h,
    v6.vaso_legacy_only_any AS vaso_legacy_only_any_0_6h,
    v6.vaso_new_only_any AS vaso_new_only_any_0_6h,
    v6.norepinephrine_corrected_positive_rate_any AS norepinephrine_corrected_positive_rate_any_0_6h,
    v6.epinephrine_corrected_positive_rate_any AS epinephrine_corrected_positive_rate_any_0_6h,
    v6.phenylephrine_corrected_positive_rate_any AS phenylephrine_corrected_positive_rate_any_0_6h,
    v6.vasopressin_corrected_positive_rate_any AS vasopressin_corrected_positive_rate_any_0_6h,
    v6.dopamine_corrected_positive_rate_any AS dopamine_corrected_positive_rate_any_0_6h,
    v12.niv_specific_chart_any AS niv_specific_chart_any_0_12h,
    v12.niv_specific_chart_unconflicted_any AS niv_specific_chart_unconflicted_any_0_12h,
    v12.niv_specific_chart_conflict_n AS niv_specific_chart_conflict_n_0_12h,
    v12.niv_specific_chart_n AS niv_specific_chart_n_0_12h,
    v12.niv_specific_chart_labels AS niv_specific_chart_labels_0_12h,
    v12.niv_treatment_validated_any AS niv_treatment_validated_any_0_12h,
    v12.niv_treatment_validated_paths AS niv_treatment_validated_paths_0_12h,
    v12.niv_treatment_other_candidate_paths AS niv_treatment_other_candidate_paths_0_12h,
    v12.niv_both_sources_any AS niv_both_sources_any_0_12h,
    v12.niv_legacy_any AS niv_legacy_any_0_12h,
    v12.niv_legacy_only_any AS niv_legacy_only_any_0_12h,
    v12.niv_new_only_any AS niv_new_only_any_0_12h,
    v12.vaso_name_order_any AS vaso_name_order_any_0_12h,
    v12.vaso_systemic_order_any AS vaso_systemic_order_any_0_12h,
    v12.vaso_order_uncertain_route_any AS vaso_order_uncertain_route_any_0_12h,
    v12.vaso_order_excluded_local_n AS vaso_order_excluded_local_n_0_12h,
    v12.vaso_order_cancelled_or_unknown_n AS vaso_order_cancelled_or_unknown_n_0_12h,
    v12.vaso_order_unmapped_legacy_n AS vaso_order_unmapped_legacy_n_0_12h,
    v12.vaso_order_unmapped_legacy_names AS vaso_order_unmapped_legacy_names_0_12h,
    v12.vaso_order_eligible_names AS vaso_order_eligible_names_0_12h,
    v12.vaso_order_route_labels AS vaso_order_route_labels_0_12h,
    v12.vaso_order_late_n AS vaso_order_late_n_0_12h,
    v12.vaso_infusion_agent_record_any AS vaso_infusion_agent_record_any_0_12h,
    v12.vaso_infusion_positive_any AS vaso_infusion_positive_any_0_12h,
    v12.vaso_infusion_positive_drugrate_any AS vaso_infusion_positive_drugrate_any_0_12h,
    v12.vaso_infusion_pump_only_any AS vaso_infusion_pump_only_any_0_12h,
    v12.vaso_infusion_conflict_n AS vaso_infusion_conflict_n_0_12h,
    v12.vaso_infusion_eligible_names AS vaso_infusion_eligible_names_0_12h,
    v12.vaso_infusion_excluded_volume_or_local_n AS vaso_infusion_excluded_volume_or_local_n_0_12h,
    v12.vaso_infusion_excluded_names AS vaso_infusion_excluded_names_0_12h,
    v12.vaso_both_sources_any AS vaso_both_sources_any_0_12h,
    v12.vaso_legacy_any AS vaso_legacy_any_0_12h,
    v12.vaso_legacy_only_any AS vaso_legacy_only_any_0_12h,
    v12.vaso_new_only_any AS vaso_new_only_any_0_12h,
    v12.norepinephrine_corrected_positive_rate_any AS norepinephrine_corrected_positive_rate_any_0_12h,
    v12.epinephrine_corrected_positive_rate_any AS epinephrine_corrected_positive_rate_any_0_12h,
    v12.phenylephrine_corrected_positive_rate_any AS phenylephrine_corrected_positive_rate_any_0_12h,
    v12.vasopressin_corrected_positive_rate_any AS vasopressin_corrected_positive_rate_any_0_12h,
    v12.dopamine_corrected_positive_rate_any AS dopamine_corrected_positive_rate_any_0_12h,
    v24.niv_specific_chart_any AS niv_specific_chart_any_0_24h,
    v24.niv_specific_chart_unconflicted_any AS niv_specific_chart_unconflicted_any_0_24h,
    v24.niv_specific_chart_conflict_n AS niv_specific_chart_conflict_n_0_24h,
    v24.niv_specific_chart_n AS niv_specific_chart_n_0_24h,
    v24.niv_specific_chart_labels AS niv_specific_chart_labels_0_24h,
    v24.niv_treatment_validated_any AS niv_treatment_validated_any_0_24h,
    v24.niv_treatment_validated_paths AS niv_treatment_validated_paths_0_24h,
    v24.niv_treatment_other_candidate_paths AS niv_treatment_other_candidate_paths_0_24h,
    v24.niv_both_sources_any AS niv_both_sources_any_0_24h,
    v24.niv_legacy_any AS niv_legacy_any_0_24h,
    v24.niv_legacy_only_any AS niv_legacy_only_any_0_24h,
    v24.niv_new_only_any AS niv_new_only_any_0_24h,
    v24.vaso_name_order_any AS vaso_name_order_any_0_24h,
    v24.vaso_systemic_order_any AS vaso_systemic_order_any_0_24h,
    v24.vaso_order_uncertain_route_any AS vaso_order_uncertain_route_any_0_24h,
    v24.vaso_order_excluded_local_n AS vaso_order_excluded_local_n_0_24h,
    v24.vaso_order_cancelled_or_unknown_n AS vaso_order_cancelled_or_unknown_n_0_24h,
    v24.vaso_order_unmapped_legacy_n AS vaso_order_unmapped_legacy_n_0_24h,
    v24.vaso_order_unmapped_legacy_names AS vaso_order_unmapped_legacy_names_0_24h,
    v24.vaso_order_eligible_names AS vaso_order_eligible_names_0_24h,
    v24.vaso_order_route_labels AS vaso_order_route_labels_0_24h,
    v24.vaso_order_late_n AS vaso_order_late_n_0_24h,
    v24.vaso_infusion_agent_record_any AS vaso_infusion_agent_record_any_0_24h,
    v24.vaso_infusion_positive_any AS vaso_infusion_positive_any_0_24h,
    v24.vaso_infusion_positive_drugrate_any AS vaso_infusion_positive_drugrate_any_0_24h,
    v24.vaso_infusion_pump_only_any AS vaso_infusion_pump_only_any_0_24h,
    v24.vaso_infusion_conflict_n AS vaso_infusion_conflict_n_0_24h,
    v24.vaso_infusion_eligible_names AS vaso_infusion_eligible_names_0_24h,
    v24.vaso_infusion_excluded_volume_or_local_n AS vaso_infusion_excluded_volume_or_local_n_0_24h,
    v24.vaso_infusion_excluded_names AS vaso_infusion_excluded_names_0_24h,
    v24.vaso_both_sources_any AS vaso_both_sources_any_0_24h,
    v24.vaso_legacy_any AS vaso_legacy_any_0_24h,
    v24.vaso_legacy_only_any AS vaso_legacy_only_any_0_24h,
    v24.vaso_new_only_any AS vaso_new_only_any_0_24h,
    v24.norepinephrine_corrected_positive_rate_any AS norepinephrine_corrected_positive_rate_any_0_24h,
    v24.epinephrine_corrected_positive_rate_any AS epinephrine_corrected_positive_rate_any_0_24h,
    v24.phenylephrine_corrected_positive_rate_any AS phenylephrine_corrected_positive_rate_any_0_24h,
    v24.vasopressin_corrected_positive_rate_any AS vasopressin_corrected_positive_rate_any_0_24h,
    v24.dopamine_corrected_positive_rate_any AS dopamine_corrected_positive_rate_any_0_24h,
    i6.imv_pre_cutoff_mapped_chart_any AS imv_pre_cutoff_mapped_chart_any_6h,
    i6.imv_pre_cutoff_mapped_chart_entered_any AS imv_pre_cutoff_mapped_chart_entered_any_6h,
    i6.imv_pre_cutoff_ett_chart_any AS imv_pre_cutoff_ett_chart_any_6h,
    i6.imv_pre_cutoff_ett_chart_entered_any AS imv_pre_cutoff_ett_chart_entered_any_6h,
    i6.imv_pre_cutoff_rc_invasive_airway_any AS imv_pre_cutoff_rc_invasive_airway_any_6h,
    i6.imv_recent_mapped_chart_any AS imv_recent_mapped_chart_any_6h,
    i6.imv_cover_current_interval_n AS imv_cover_current_interval_n_6h,
    i6.imv_cover_prior_interval_n AS imv_cover_prior_interval_n_6h,
    i6.imv_cover_current_invasive_airway_n AS imv_cover_current_invasive_airway_n_6h,
    i6.imv_cover_current_trach_airway_n AS imv_cover_current_trach_airway_n_6h,
    i6.imv_cover_current_noninvasive_interface_n AS imv_cover_current_noninvasive_interface_n_6h,
    i6.imv_cover_current_unknown_airway_n AS imv_cover_current_unknown_airway_n_6h,
    i6.imv_cover_current_other_airway_n AS imv_cover_current_other_airway_n_6h,
    i6.imv_cover_current_airway_labels AS imv_cover_current_airway_labels_6h,
    i6.imv_cover_prior_same_row_airway_labels_qc AS imv_cover_prior_same_row_airway_labels_qc_6h,
    i6.imv_cover_current_invasive_airway_entered_by_cutoff_n AS imv_cover_current_invasive_airway_entered_by_cutoff_n_6h,
    i6.imv_cover_current_invasive_airway_late_n AS imv_cover_current_invasive_airway_late_n_6h,
    i6.imv_retrospective_corrob_any AS imv_retrospective_corrob_any_6h,
    i6.imv_precutoff_documented_corrob_any AS imv_precutoff_documented_corrob_any_6h,
    i6.imv_fallback_unconfirmed_flag AS imv_fallback_unconfirmed_flag_6h,
    i12.imv_pre_cutoff_mapped_chart_any AS imv_pre_cutoff_mapped_chart_any_12h,
    i12.imv_pre_cutoff_mapped_chart_entered_any AS imv_pre_cutoff_mapped_chart_entered_any_12h,
    i12.imv_pre_cutoff_ett_chart_any AS imv_pre_cutoff_ett_chart_any_12h,
    i12.imv_pre_cutoff_ett_chart_entered_any AS imv_pre_cutoff_ett_chart_entered_any_12h,
    i12.imv_pre_cutoff_rc_invasive_airway_any AS imv_pre_cutoff_rc_invasive_airway_any_12h,
    i12.imv_recent_mapped_chart_any AS imv_recent_mapped_chart_any_12h,
    i12.imv_cover_current_interval_n AS imv_cover_current_interval_n_12h,
    i12.imv_cover_prior_interval_n AS imv_cover_prior_interval_n_12h,
    i12.imv_cover_current_invasive_airway_n AS imv_cover_current_invasive_airway_n_12h,
    i12.imv_cover_current_trach_airway_n AS imv_cover_current_trach_airway_n_12h,
    i12.imv_cover_current_noninvasive_interface_n AS imv_cover_current_noninvasive_interface_n_12h,
    i12.imv_cover_current_unknown_airway_n AS imv_cover_current_unknown_airway_n_12h,
    i12.imv_cover_current_other_airway_n AS imv_cover_current_other_airway_n_12h,
    i12.imv_cover_current_airway_labels AS imv_cover_current_airway_labels_12h,
    i12.imv_cover_prior_same_row_airway_labels_qc AS imv_cover_prior_same_row_airway_labels_qc_12h,
    i12.imv_cover_current_invasive_airway_entered_by_cutoff_n AS imv_cover_current_invasive_airway_entered_by_cutoff_n_12h,
    i12.imv_cover_current_invasive_airway_late_n AS imv_cover_current_invasive_airway_late_n_12h,
    i12.imv_retrospective_corrob_any AS imv_retrospective_corrob_any_12h,
    i12.imv_precutoff_documented_corrob_any AS imv_precutoff_documented_corrob_any_12h,
    i12.imv_fallback_unconfirmed_flag AS imv_fallback_unconfirmed_flag_12h,
    i24.imv_pre_cutoff_mapped_chart_any AS imv_pre_cutoff_mapped_chart_any_24h,
    i24.imv_pre_cutoff_mapped_chart_entered_any AS imv_pre_cutoff_mapped_chart_entered_any_24h,
    i24.imv_pre_cutoff_ett_chart_any AS imv_pre_cutoff_ett_chart_any_24h,
    i24.imv_pre_cutoff_ett_chart_entered_any AS imv_pre_cutoff_ett_chart_entered_any_24h,
    i24.imv_pre_cutoff_rc_invasive_airway_any AS imv_pre_cutoff_rc_invasive_airway_any_24h,
    i24.imv_recent_mapped_chart_any AS imv_recent_mapped_chart_any_24h,
    i24.imv_cover_current_interval_n AS imv_cover_current_interval_n_24h,
    i24.imv_cover_prior_interval_n AS imv_cover_prior_interval_n_24h,
    i24.imv_cover_current_invasive_airway_n AS imv_cover_current_invasive_airway_n_24h,
    i24.imv_cover_current_trach_airway_n AS imv_cover_current_trach_airway_n_24h,
    i24.imv_cover_current_noninvasive_interface_n AS imv_cover_current_noninvasive_interface_n_24h,
    i24.imv_cover_current_unknown_airway_n AS imv_cover_current_unknown_airway_n_24h,
    i24.imv_cover_current_other_airway_n AS imv_cover_current_other_airway_n_24h,
    i24.imv_cover_current_airway_labels AS imv_cover_current_airway_labels_24h,
    i24.imv_cover_prior_same_row_airway_labels_qc AS imv_cover_prior_same_row_airway_labels_qc_24h,
    i24.imv_cover_current_invasive_airway_entered_by_cutoff_n AS imv_cover_current_invasive_airway_entered_by_cutoff_n_24h,
    i24.imv_cover_current_invasive_airway_late_n AS imv_cover_current_invasive_airway_late_n_24h,
    i24.imv_retrospective_corrob_any AS imv_retrospective_corrob_any_24h,
    i24.imv_precutoff_documented_corrob_any AS imv_precutoff_documented_corrob_any_24h,
    i24.imv_fallback_unconfirmed_flag AS imv_fallback_unconfirmed_flag_24h,
    s2.s2_index_n,
    s2.s2_with_paired_bg_n,
    s2.s2_without_paired_bg_n,
    s2.s2_group_balance_qc,
    s2.s2_main_n,
    s2.s2_main_corrected_6h_match_scope_qc,
    s2.s2_corrected_missing_any_n,
    s2.s2_main_legacy_niv_mismatch_n,
    s2.s2_main_legacy_vaso_mismatch_n,
    s2.s2_with_bg_niv_legacy_any_n,
    s2.s2_with_bg_niv_specific_chart_unconflicted_any_n,
    s2.s2_with_bg_niv_treatment_validated_any_n,
    s2.s2_with_bg_niv_documented_evidence_any_n,
    s2.s2_with_bg_niv_both_sources_any_n,
    s2.s2_with_bg_vaso_legacy_any_n,
    s2.s2_with_bg_vaso_systemic_order_any_n,
    s2.s2_with_bg_vaso_infusion_positive_any_n,
    s2.s2_with_bg_vaso_infusion_positive_drugrate_any_n,
    s2.s2_with_bg_vaso_documented_evidence_any_n,
    s2.s2_with_bg_vaso_both_sources_any_n,
    s2.s2_without_bg_niv_legacy_any_n,
    s2.s2_without_bg_niv_specific_chart_unconflicted_any_n,
    s2.s2_without_bg_niv_treatment_validated_any_n,
    s2.s2_without_bg_niv_documented_evidence_any_n,
    s2.s2_without_bg_niv_both_sources_any_n,
    s2.s2_without_bg_vaso_legacy_any_n,
    s2.s2_without_bg_vaso_systemic_order_any_n,
    s2.s2_without_bg_vaso_infusion_positive_any_n,
    s2.s2_without_bg_vaso_infusion_positive_drugrate_any_n,
    s2.s2_without_bg_vaso_documented_evidence_any_n,
    s2.s2_without_bg_vaso_both_sources_any_n
FROM tmp_eicu_l24_cohort c
JOIN eicu_crd.patient p USING(patientunitstayid)
JOIN tmp_eicu_e_long w6 ON w6.patientunitstayid=c.patientunitstayid AND w6.cutoff_min=360
JOIN tmp_eicu_e_long w12 ON w12.patientunitstayid=c.patientunitstayid AND w12.cutoff_min=720
JOIN tmp_eicu_e_long w24 ON w24.patientunitstayid=c.patientunitstayid AND w24.cutoff_min=1440
JOIN tmp_eicu_e_v2_corrected v6 ON v6.patientunitstayid=c.patientunitstayid AND v6.cutoff_min=360
JOIN tmp_eicu_e_v2_corrected v12 ON v12.patientunitstayid=c.patientunitstayid AND v12.cutoff_min=720
JOIN tmp_eicu_e_v2_corrected v24 ON v24.patientunitstayid=c.patientunitstayid AND v24.cutoff_min=1440
JOIN tmp_eicu_e_v2_imv_audit i6 ON i6.patientunitstayid=c.patientunitstayid AND i6.cutoff_min=360
JOIN tmp_eicu_e_v2_imv_audit i12 ON i12.patientunitstayid=c.patientunitstayid AND i12.cutoff_min=720
JOIN tmp_eicu_e_v2_imv_audit i24 ON i24.patientunitstayid=c.patientunitstayid AND i24.cutoff_min=1440
CROSS JOIN tmp_eicu_e_v2_s2 s2
ORDER BY c.uniquepid,c.patienthealthsystemstayid,c.patientunitstayid;
