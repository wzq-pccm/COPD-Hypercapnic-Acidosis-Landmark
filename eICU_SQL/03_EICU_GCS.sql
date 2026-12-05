-- ============================================================================
-- 03 | eICU-CRD: Glasgow Coma Scale (GCS)
-- Database: eICU-CRD v2.0 | PostgreSQL
-- Study: Comparative prognostic performance of later versus earlier clinical
-- information in ICU patients with COPD and documented hypercapnic acidosis.
--
-- Provenance: original EICU-03.txt, with only its local COPD diagnosis
-- dictionary predicate replaced by the direct ICD predicate used in module 01
-- and the revision modules (EICU-A through E-v2). All other executable rules,
-- output aliases and ordering are retained. Standalone: execute the complete
-- WITH ... SELECT statement as one task. No other module must be run first.
--
-- Required relations (schema eicu_crd): diagnosis, patient, lab, nursecharting.
-- Historical lab import dependency: lab.labnameid (100090 = pH, 100086 =
-- PaCO2). Verify an equivalent mapping if the column or codes differ in a
-- local installation. Arterial origin of the pair is not independently
-- verified. No local diagnosis dictionary is queried.
--
-- Cohort: one adult index ICU stay per uniquepid (unitvisitnumber = 1,
-- lowest eligible patientunitstayid); historical age fallback to 90 for
-- nonnumeric or NULL ages; select the closest complete same-offset pH/PaCO2
-- pair during ICU -12 to +6 h, earlier offset on ties, then apply pH < 7.35
-- and PaCO2 > 45. Retain the original offset-based 24-h eligibility rule,
-- including its handling of NULL hospital discharge offsets.
--
-- GCS source: nursecharting, observation offset 0 through cutoff inclusive
-- (720 or 1440 minutes). At each offset, prefer a valid recorded total (3-15);
-- otherwise reconstruct from valid Eye (1-4), Verbal (1-5), Motor (1-6)
-- components recorded at exactly the same offset. For duplicate valid totals
-- or components at that offset, select the latest entry offset, then largest
-- nursingchartid (NULLS LAST). Original label matching, numeric parsing,
-- range checks and integer casts are preserved. No APACHE substitution,
-- no default numerical score for intubation/sedation, no imputation in SQL.
-- An earlier valid GCS may still be the last observation at the later cutoff;
-- if no eligible valid observation exists in the whole window, return NULL.
-- Entry offsets are used for duplicate ranking, not an entry-time cutoff.
-- The original predictors are retrospective, not validated real-time inputs.
--
-- Module 10 (EICU-D) audits documentation, selected GCS components and IMV
-- context, and separately evaluates entry-restricted GCS as a timing proxy.
-- Its expanded documentation labels and text flags are QC only; they do not
-- redefine the original predictors. Module 11 (EICU-E-v2) audits sedative
-- infusion evidence. Do not replace the original GCS with those QC variables.
--
-- Output: six columns, one row per eligible landmark ICU stay.
-- Suggested local export: EICU-03.csv or EICU-03.xlsx, without a row limit.
-- Merge by patientunitstayid, verifying uniquepid and patienthealthsystemstayid
-- agreement; retain one set of IDs and landmark_hour. Add gcs_last_12h and
-- gcs_last_24h to the primary cohort; R0 copies them to the model aliases
-- m12_gcs_last_by_12h and m24_gcs_last_by_24h.
-- Study snapshot QC targets (R0): 2,112 unique stays/patients; observed GCS
-- at 12 h = 1,452 (missing = 660); at 24 h = 1,542 (missing = 570).
-- Observed scores in [3,15]. Recheck all three IDs and per-stay scores,
-- including NULLs, against the original merged data and modules 01/10/11.
-- Targets are not forced by this SQL. Static comparison is not a database run.
--
-- Data governance: outputs contain credentialed patient-level records. Keep
-- identifiers, local exports and intermediate data out of public repositories.
-- ============================================================================

-- STEP 1. Identify COPD-related ICU stays using direct ICD codes.
-- COPD: ICD-9-CM 491.20 or ICD-10-CM J44.9.
-- AECOPD: ICD-9-CM 491.21 or ICD-10-CM J44.1.
-- Match at patientunitstayid level, using the same direct ICD predicate
-- as module 01 and the revision modules. No local dictionary is queried.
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
-- STEP 3. Pair pH and PaCO2 measured at the same laboratory offset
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
--   remain in hospital
-- =========================================================
eligible_24h AS MATERIALIZED (
    SELECT
        b.uniquepid,
        b.patienthealthsystemstayid,
        b.patientunitstayid,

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

-- =========================================================
-- STEP 6. Extract raw GCS-related nurse charting records
--
-- Source window:
--   ICU 0-24 hours
-- =========================================================
gcs_raw AS MATERIALIZED (
    SELECT
        e.patientunitstayid,

        nc.nursingchartoffset AS offset_min,
        nc.nursingchartentryoffset AS entry_offset_min,
        nc.nursingchartid,

        LOWER(
            TRIM(
                COALESCE(
                    nc.nursingchartcelltypevallabel,
                    ''
                )
            )
        ) AS label,

        LOWER(
            TRIM(
                COALESCE(
                    nc.nursingchartcelltypevalname,
                    ''
                )
            )
        ) AS name,

        TRIM(
            COALESCE(
                nc.nursingchartvalue,
                ''
            )
        ) AS raw_value,

        CASE
            WHEN TRIM(
                     COALESCE(
                         nc.nursingchartvalue,
                         ''
                     )
                 ) ~ '^[0-9]+([.][0-9]+)?$'
            THEN TRIM(nc.nursingchartvalue)::numeric
            ELSE NULL
        END AS numeric_value

    FROM eligible_24h AS e

    INNER JOIN eicu_crd.nursecharting AS nc
        ON nc.patientunitstayid = e.patientunitstayid

       AND nc.nursingchartoffset BETWEEN
           0 AND e.landmark_offset_min

    WHERE
           LOWER(
               TRIM(
                   COALESCE(
                       nc.nursingchartcelltypevallabel,
                       ''
                   )
               )
           ) LIKE '%glasgow%'

        OR LOWER(
               TRIM(
                   COALESCE(
                       nc.nursingchartcelltypevalname,
                       ''
                   )
               )
           ) LIKE '%glasgow%'

        OR LOWER(
               TRIM(
                   COALESCE(
                       nc.nursingchartcelltypevalname,
                       ''
                   )
               )
           ) LIKE '%gcs%'
),

-- =========================================================
-- STEP 7. Identify explicitly recorded total GCS
--
-- Confirmed formats:
--   label = glasgow coma score
--   name  = gcs total
--
-- or:
--   label = score (glasgow coma scale)
--   name  = value
--
-- If duplicate records exist at the same offset, retain
-- the most recently entered record.
-- =========================================================
recorded_total_ranked AS (
    SELECT
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,

        numeric_value::integer AS gcs_total,

        ROW_NUMBER() OVER (
            PARTITION BY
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
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,
        gcs_total

    FROM recorded_total_ranked

    WHERE rn = 1
),

-- =========================================================
-- STEP 8. Identify numeric GCS component records
--
-- Components:
--   Eye
--   Verbal
--   Motor
-- =========================================================
gcs_component_candidates AS (
    SELECT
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
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,
        component_name,
        component_value,

        ROW_NUMBER() OVER (
            PARTITION BY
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
        patientunitstayid,
        offset_min
),

-- =========================================================
-- Reconstruct total only when all three components exist
-- at exactly the same nursing-chart offset
-- =========================================================
gcs_component_total AS (
    SELECT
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
-- STEP 9. Combine recorded and reconstructed totals
--
-- Priority at the same offset:
--   recorded total = priority 1
--   component sum  = priority 2
-- =========================================================
gcs_total_candidates AS (
    SELECT
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,
        gcs_total,
        1::integer AS source_priority

    FROM gcs_total_recorded

    UNION ALL

    SELECT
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
        patientunitstayid,
        offset_min
    )
        patientunitstayid,
        offset_min,
        entry_offset_min,
        nursingchartid,
        gcs_total,
        source_priority

    FROM gcs_total_candidates

    ORDER BY
        patientunitstayid,
        offset_min,
        source_priority ASC,
        entry_offset_min DESC NULLS LAST,
        nursingchartid DESC NULLS LAST
),

-- =========================================================
-- STEP 10. Select the last valid GCS by nursing-chart offset.
-- 12-h selection uses observation offsets 0 through 720 minutes inclusive,
-- within the common 24-h landmark cohort. Entry offsets rank duplicates;
-- they are not restricted to the information cutoff. Later entry of earlier
-- observations is possible. Module 10 evaluates an entry-restricted proxy.
-- =========================================================
gcs_last_12h AS (
    SELECT DISTINCT ON (patientunitstayid)
        patientunitstayid,

        gcs_total::integer AS gcs_last_12h

    FROM gcs_at_offset

    WHERE offset_min BETWEEN 0 AND 720

    ORDER BY
        patientunitstayid,
        offset_min DESC,
        entry_offset_min DESC NULLS LAST,
        nursingchartid DESC NULLS LAST,
        source_priority ASC
),

-- =========================================================
-- Select the last valid GCS by 24 h (offset 0 through 1440 inclusive)
-- =========================================================
gcs_last_24h AS (
    SELECT DISTINCT ON (patientunitstayid)
        patientunitstayid,

        gcs_total::integer AS gcs_last_24h

    FROM gcs_at_offset

    WHERE offset_min BETWEEN 0 AND 1440

    ORDER BY
        patientunitstayid,
        offset_min DESC,
        entry_offset_min DESC NULLS LAST,
        nursingchartid DESC NULLS LAST,
        source_priority ASC
)

-- =========================================================
-- STEP 11. Final output
--
-- LEFT JOIN preserves all eligible 24-hour patients.
-- Both variables are extracted in the same 24-hour cohort:
--   gcs_last_12h = last valid GCS by ICU +12 h
--   gcs_last_24h = last valid GCS by ICU +24 h
--
-- If no valid GCS is available in the corresponding window,
-- that variable remains NULL.
-- =========================================================
SELECT
    e.uniquepid,
    e.patienthealthsystemstayid,
    e.patientunitstayid,

    e.landmark_hour,

    g12.gcs_last_12h,
    g24.gcs_last_24h

FROM eligible_24h AS e

LEFT JOIN gcs_last_12h AS g12
    ON g12.patientunitstayid = e.patientunitstayid

LEFT JOIN gcs_last_24h AS g24
    ON g24.patientunitstayid = e.patientunitstayid

ORDER BY
    e.uniquepid,
    e.patienthealthsystemstayid,
    e.patientunitstayid;
