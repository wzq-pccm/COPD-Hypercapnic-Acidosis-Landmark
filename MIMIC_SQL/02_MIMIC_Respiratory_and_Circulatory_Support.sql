-- ============================================================================
-- 02 | MIMIC-IV: Respiratory and circulatory support extraction
-- Database: MIMIC-IV v3.1 | PostgreSQL (12 or later for MATERIALIZED CTEs)
-- Study: Comparative prognostic performance of later versus earlier clinical
-- information in ICU patients with COPD and documented hypercapnic acidosis.
--
-- Provenance: original MIMIC-02.txt (arterial-only Version 2).
-- All executable SQL and the original output schema are retained. Only
-- comments have been revised to clarify the role of this historical extract.
-- This script is a standalone WITH ... SELECT query; it reconstructs the
-- common 24-hour landmark cohort and does not require temporary tables from 01.
--
-- Required source relations (existing local MIMIC-IV derived concepts):
--   mimiciv_hosp.diagnoses_icd, mimiciv_hosp.admissions
--   mimiciv_derived.icustay_detail, mimiciv_derived.age, mimiciv_derived.bg,
--   mimiciv_derived.ventilation, mimiciv_derived.vasoactive_agent
-- The supplied script does not identify the historical version of the derived
-- concepts. Record the local version when reproducing the analysis.
--
-- Output: one row per selected 24-hour landmark ICU stay (40 columns).
-- Suggested local export: MIMIC-02.csv or MIMIC-02.xlsx (all rows).
-- Merge with the primary extract (01) by stay_id after checking uniqueness,
-- exact agreement of the stay_id sets, and matching subject_id and hadm_id.
-- Preserve the original column names; retain duplicate audit fields separately
-- or reconcile them explicitly during data integration.
--
-- Primary predictor fields: imv_status_12h, imv_status_24h.
-- Original descriptive fields: niv_any_0_6h, vasopressor_any_0_6h.
-- The latter are retained for historical reproduction and source QC; they are
-- NOT model predictors. For the revised Table 1, use the documented-evidence
-- fields from module 11 (MIMIC-E): niv_documented_evidence_any_0_6h and
-- vaso_documented_evidence_any_0_6h. Preserve original flags in the local data
-- for R0 consistency checks. Do not replace the primary IMV predictors with
-- the entry-restricted or other timing proxies produced by module 11.
--
-- Study-snapshot reference counts (validation targets, not enforced filters):
--   Unique stays/patients = 1009; IMV at 12 h = 503; IMV at 24 h = 382.
--   Original NIV during 0-6 h = 36; original vasopressors during 0-6 h = 439.
--   Revised documented NIV = 136; revised documented vasopressors = 439
--   (from module 11, not the output of this query).
-- Check that the binary predictor and descriptive flags are nonmissing 0/1.
-- This module does not calculate the primary post-landmark outcome; verify the
-- 201 primary outcome events in module 01, not via hospital_expire_flag.
--
-- Timing limitation: IMV status is reconstructed retrospectively using
-- derived ventilation intervals. Interval start and end rules are retained,
-- but a derived interval may incorporate documentation after the cutoff.
-- This is not a verified real-time data-availability audit. A zero flag means
-- no qualifying interval was identified, not proof that treatment was absent.
--
-- Data governance: this query returns credentialed patient-level records.
-- Keep all exports and identifiers local. Share only the extraction code.
-- ============================================================================

-- ============================================================================
-- MIMIC-IV COPD with documented early hypercapnic acidosis
-- Respiratory and circulatory support extraction for the 24-hour landmark
-- Version 2 (arterial-only): match the first M12-L24/M24-L24 extraction SQL
-- by restricting the eligibility paired blood gas to bg.specimen = 'ART.'.
--
-- PRIMARY COMPARISON IN THE COMMON 24-HOUR COHORT
--   imv_status_12h
--       Ongoing invasive mechanical ventilation at ICU admission +12 hours.
--       This predictor is defined at the +12-hour cutoff (not +24 hours).
--
--   imv_status_24h
--       Ongoing invasive mechanical ventilation at ICU admission +24 hours.
--
-- ORIGINAL DESCRIPTIVE VARIABLES (NOT PRIMARY MODEL PREDICTORS)
--   niv_any_0_6h
--       Original derived NIV interval evidence from ICU admission to +6 hours.
--
--   vasopressor_any_0_6h
--       Original derived vasopressor interval evidence during ICU 0-6 hours.
--
-- DATABASE-SPECIFIC IMPLEMENTATION
--   MIMIC-IV uses interval-based derived concepts:
--     mimiciv_derived.ventilation
--     mimiciv_derived.vasoactive_agent
--
--   IMV status is determined directly from whether an InvasiveVent interval
--   spans the exact 12-hour or 24-hour time point.
--
-- IMPORTANT SAFEGUARDS
--   - The common cohort contains only patients alive, still hospitalized,
--     and still in the ICU at ICU +24 hours.
--   - imv_status_12h uses intervals covering ICU +12 hours. The derived
--     intervals are retrospective; later documentation may inform their
--     endpoints or classification. Real-time availability is not established.
--   - "Any IMV during a window" is retained only for quality control.
--     It is not used as the model predictor.
--   - Tracheostomy alone is not classified as active IMV.
--     Only ventilation_status = 'InvasiveVent' defines active IMV.
--   - NIV uses ventilation_status = 'NonInvasiveVent'.
--   - HFNC and supplemental oxygen are not classified as NIV.
--   - Vasopressors include dopamine, epinephrine, norepinephrine,
--     phenylephrine, and vasopressin.
--   - Dobutamine and milrinone are not counted as vasopressors.
--
-- LOCKED COHORT DEFINITION -- exactly aligned with first arterial-only SQL
--   1) Adults with a COPD-related diagnosis (NOT restricted to AECOPD).
--   2) First selected ICU stay per patient, before ABG eligibility.
--   3) Only bg.specimen = 'ART.' with paired pH/PaCO2 in the SAME record.
--   4) Select the complete arterial record closest to ICU admission from
--      ICU -12 h to +6 h; break equal-distance ties in favor of earlier time.
--   5) Then require pH < 7.35 and PaCO2 > 45 mmHg.
--   6) Alive, hospitalized, and still in ICU at ICU +24 h.
-- Reference cohort in module 01: 1009 stays, 201 primary outcome events.
-- These are reference figures only, NOT enforced by this query.
-- Re-run and compare both stay_id lists to confirm exact overlap.
--
-- FINAL OUTPUT
--   One row per eligible ICU stay in the common 24-hour landmark cohort.
-- ============================================================================

WITH
settings AS (
    SELECT
        6::integer AS descriptive_window_hour,
        12::integer AS comparison_landmark_hour,
        24::integer AS updated_landmark_hour
),

-- ============================================================================
-- COPD-related hospital admissions (same ICD codes as first SQL)
-- ============================================================================
included_copd_hadm AS (
    SELECT DISTINCT
        d.hadm_id
    FROM mimiciv_hosp.diagnoses_icd AS d
    WHERE
        (
            d.icd_version = 9
            AND d.icd_code IN (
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
            d.icd_version = 10
            AND d.icd_code IN (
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
        )
),

-- ============================================================================
-- Rank the first ICU stay per patient among COPD-related admissions.
-- This ordering is intentionally kept consistent with the locked cohort.
-- ============================================================================
basic_ranked AS (
    SELECT
        icu.subject_id,
        icu.stay_id,
        icu.hadm_id,
        icu.icu_intime,
        icu.icu_outtime,
        icu.admittime,
        icu.gender,
        age.age,
        ROW_NUMBER() OVER (
            PARTITION BY icu.subject_id
            ORDER BY
                icu.icu_intime ASC,
                icu.stay_id ASC
        ) AS rn
    FROM mimiciv_derived.icustay_detail AS icu
    INNER JOIN included_copd_hadm AS copd
        ON copd.hadm_id = icu.hadm_id
    INNER JOIN mimiciv_derived.age AS age
        ON age.hadm_id = icu.hadm_id
    WHERE icu.first_icu_stay = TRUE
      AND age.age BETWEEN 18 AND 120
),

basic AS MATERIALIZED (
    SELECT
        subject_id,
        stay_id,
        hadm_id,
        icu_intime,
        icu_outtime,
        admittime,
        gender,
        age
    FROM basic_ranked
    WHERE rn = 1
),

-- ============================================================================
-- Complete paired ARTERIAL pH/PaCO2 candidates in ICU -12 h to +6 h
-- Strictly exclude venous, mixed, and unknown-specimen records. Filters
-- occur BEFORE closest-record selection to mirror the first extraction.
-- ============================================================================
baseline_abg_candidates AS MATERIALIZED (
    SELECT
        b.subject_id,
        b.stay_id,
        b.hadm_id,
        b.icu_intime,
        bg.charttime,
        bg.ph,
        bg.pco2,
        ROW_NUMBER() OVER (
            PARTITION BY b.stay_id
            ORDER BY
                ABS(
                    EXTRACT(
                        EPOCH FROM (bg.charttime - b.icu_intime)
                    )
                ) ASC,
                bg.charttime ASC
        ) AS rn
    FROM basic AS b
    INNER JOIN mimiciv_derived.bg AS bg
        ON bg.subject_id = b.subject_id
       AND bg.hadm_id = b.hadm_id
       AND bg.charttime >= b.icu_intime - INTERVAL '12 hour'
       AND bg.charttime <= b.icu_intime + INTERVAL '6 hour'
    WHERE bg.ph IS NOT NULL
      AND bg.pco2 IS NOT NULL
      AND bg.specimen = 'ART.'
),

-- ============================================================================
-- Select the closest complete ARTERIAL paired gas first;
-- apply hypercapnic-acidosis thresholds only AFTER that selection.
-- ============================================================================
baseline_abg AS (
    SELECT
        subject_id,
        stay_id,
        hadm_id,
        charttime AS baseline_bg_time,
        ph AS baseline_ph,
        pco2 AS baseline_pco2,
        ROUND(
            (
                EXTRACT(
                    EPOCH FROM (charttime - icu_intime)
                ) / 3600.0
            )::numeric,
            3
        ) AS baseline_hours_from_icu,
        CASE
            WHEN charttime < icu_intime THEN 'pre_icu'
            WHEN charttime = icu_intime THEN 'at_icu'
            ELSE 'post_icu'
        END AS baseline_bg_position
    FROM baseline_abg_candidates
    WHERE rn = 1
),

baseline_acidosis AS (
    SELECT *
    FROM baseline_abg
    WHERE baseline_ph < 7.35
      AND baseline_pco2 > 45
),

-- ============================================================================
-- Common 24-hour landmark cohort
-- ============================================================================
eligible_24h AS MATERIALIZED (
    SELECT
        b.subject_id,
        b.stay_id,
        b.hadm_id,
        b.admittime,
        b.icu_intime,
        b.icu_outtime,
        adm.dischtime,
        adm.deathtime,
        adm.hospital_expire_flag,
        b.gender,
        b.age,

        abg.baseline_bg_time,
        abg.baseline_bg_position,
        abg.baseline_hours_from_icu,
        abg.baseline_ph,
        abg.baseline_pco2,

        s.updated_landmark_hour AS landmark_hour,

        b.icu_intime
            + (s.descriptive_window_hour * INTERVAL '1 hour')
            AS landmark_time_6h,

        b.icu_intime
            + (s.comparison_landmark_hour * INTERVAL '1 hour')
            AS landmark_time_12h,

        b.icu_intime
            + (s.updated_landmark_hour * INTERVAL '1 hour')
            AS landmark_time_24h

    FROM basic AS b
    INNER JOIN baseline_acidosis AS abg
        ON abg.stay_id = b.stay_id
    CROSS JOIN settings AS s
    INNER JOIN mimiciv_hosp.admissions AS adm
        ON adm.hadm_id = b.hadm_id
    WHERE
        (
            adm.deathtime IS NULL
            OR adm.deathtime >
               b.icu_intime
               + (s.updated_landmark_hour * INTERVAL '1 hour')
        )
      AND (
            adm.dischtime IS NULL
            OR adm.dischtime >
               b.icu_intime
               + (s.updated_landmark_hour * INTERVAL '1 hour')
          )
      AND (
            b.icu_outtime IS NULL
            OR b.icu_outtime >
               b.icu_intime
               + (s.updated_landmark_hour * INTERVAL '1 hour')
          )
),

-- ============================================================================
-- Relevant ventilation intervals from ICU admission through +24 h
--
-- An interval is included when it overlaps [ICU admission, ICU +24 h].
-- ============================================================================
ventilation_intervals AS MATERIALIZED (
    SELECT
        c.subject_id,
        c.stay_id,
        c.hadm_id,
        v.starttime,
        v.endtime,
        v.ventilation_status
    FROM eligible_24h AS c
    INNER JOIN mimiciv_derived.ventilation AS v
        ON v.stay_id = c.stay_id
       AND v.starttime <= c.landmark_time_24h
       AND COALESCE(
               v.endtime,
               c.landmark_time_24h + INTERVAL '1 second'
           ) > c.icu_intime
    WHERE v.ventilation_status IN (
        'InvasiveVent',
        'NonInvasiveVent',
        'Tracheostomy',
        'HFNC',
        'SupplementalOxygen',
        'None'
    )
),

-- ============================================================================
-- Exact ongoing IMV interval at ICU +12 h
--
-- End time is treated as an exclusive boundary:
--   starttime <= landmark < endtime
-- ============================================================================
imv_interval_at_12h AS (
    SELECT DISTINCT ON (c.stay_id)
        c.stay_id,
        v.starttime AS imv_starttime_12h,
        v.endtime AS imv_endtime_12h
    FROM eligible_24h AS c
    INNER JOIN ventilation_intervals AS v
        ON v.stay_id = c.stay_id
       AND v.ventilation_status = 'InvasiveVent'
       AND v.starttime <= c.landmark_time_12h
       AND COALESCE(
               v.endtime,
               c.landmark_time_12h + INTERVAL '1 second'
           ) > c.landmark_time_12h
    ORDER BY
        c.stay_id,
        v.starttime DESC,
        v.endtime DESC NULLS LAST
),

-- ============================================================================
-- Exact ongoing IMV interval at ICU +24 h
-- ============================================================================
imv_interval_at_24h AS (
    SELECT DISTINCT ON (c.stay_id)
        c.stay_id,
        v.starttime AS imv_starttime_24h,
        v.endtime AS imv_endtime_24h
    FROM eligible_24h AS c
    INNER JOIN ventilation_intervals AS v
        ON v.stay_id = c.stay_id
       AND v.ventilation_status = 'InvasiveVent'
       AND v.starttime <= c.landmark_time_24h
       AND COALESCE(
               v.endtime,
               c.landmark_time_24h + INTERVAL '1 second'
           ) > c.landmark_time_24h
    ORDER BY
        c.stay_id,
        v.starttime DESC,
        v.endtime DESC NULLS LAST
),

-- ============================================================================
-- IMV model variables and exposure QC
-- ============================================================================
imv_features AS (
    SELECT
        c.stay_id,

        CASE
            WHEN i12.stay_id IS NOT NULL THEN 1
            ELSE 0
        END::integer AS imv_status_12h,

        CASE
            WHEN i24.stay_id IS NOT NULL THEN 1
            ELSE 0
        END::integer AS imv_status_24h,

        i12.imv_starttime_12h,
        i12.imv_endtime_12h,
        i24.imv_starttime_24h,
        i24.imv_endtime_24h,

        -- QC only: any IMV exposure during ICU 0-12 h
        MAX(
            CASE
                WHEN v.ventilation_status = 'InvasiveVent'
                 AND v.starttime <= c.landmark_time_12h
                 AND COALESCE(
                         v.endtime,
                         c.landmark_time_12h + INTERVAL '1 second'
                     ) > c.icu_intime
                THEN 1
                ELSE 0
            END
        )::integer AS imv_any_0_12h_qc,

        -- QC only: any IMV exposure during ICU 0-24 h
        MAX(
            CASE
                WHEN v.ventilation_status = 'InvasiveVent'
                 AND v.starttime <= c.landmark_time_24h
                 AND COALESCE(
                         v.endtime,
                         c.landmark_time_24h + INTERVAL '1 second'
                     ) > c.icu_intime
                THEN 1
                ELSE 0
            END
        )::integer AS imv_any_0_24h_qc,

        COUNT(*) FILTER (
            WHERE v.ventilation_status = 'InvasiveVent'
              AND v.starttime <= c.landmark_time_12h
              AND COALESCE(
                      v.endtime,
                      c.landmark_time_12h + INTERVAL '1 second'
                  ) > c.icu_intime
        )::integer AS imv_interval_count_0_12h_qc,

        COUNT(*) FILTER (
            WHERE v.ventilation_status = 'InvasiveVent'
              AND v.starttime <= c.landmark_time_24h
              AND COALESCE(
                      v.endtime,
                      c.landmark_time_24h + INTERVAL '1 second'
                  ) > c.icu_intime
        )::integer AS imv_interval_count_0_24h_qc

    FROM eligible_24h AS c
    LEFT JOIN imv_interval_at_12h AS i12
        ON i12.stay_id = c.stay_id
    LEFT JOIN imv_interval_at_24h AS i24
        ON i24.stay_id = c.stay_id
    LEFT JOIN ventilation_intervals AS v
        ON v.stay_id = c.stay_id
    GROUP BY
        c.stay_id,
        i12.stay_id,
        i12.imv_starttime_12h,
        i12.imv_endtime_12h,
        i24.stay_id,
        i24.imv_starttime_24h,
        i24.imv_endtime_24h
),

-- ============================================================================
-- Original derived NIV evidence during ICU 0-6 h (descriptive/QC only)
--
-- This is deliberately not made mutually exclusive with IMV.
-- ============================================================================
niv_features AS (
    SELECT
        c.stay_id,

        MAX(
            CASE
                WHEN v.ventilation_status = 'NonInvasiveVent'
                 AND v.starttime <= c.landmark_time_6h
                 AND COALESCE(
                         v.endtime,
                         c.landmark_time_6h + INTERVAL '1 second'
                     ) > c.icu_intime
                THEN 1
                ELSE 0
            END
        )::integer AS niv_any_0_6h,

        MIN(
            GREATEST(v.starttime, c.icu_intime)
        ) FILTER (
            WHERE v.ventilation_status = 'NonInvasiveVent'
              AND v.starttime <= c.landmark_time_6h
              AND COALESCE(
                      v.endtime,
                      c.landmark_time_6h + INTERVAL '1 second'
                  ) > c.icu_intime
        ) AS niv_first_time_0_6h,

        MAX(
            LEAST(
                COALESCE(v.endtime, c.landmark_time_6h),
                c.landmark_time_6h
            )
        ) FILTER (
            WHERE v.ventilation_status = 'NonInvasiveVent'
              AND v.starttime <= c.landmark_time_6h
              AND COALESCE(
                      v.endtime,
                      c.landmark_time_6h + INTERVAL '1 second'
                  ) > c.icu_intime
        ) AS niv_last_time_0_6h,

        COUNT(*) FILTER (
            WHERE v.ventilation_status = 'NonInvasiveVent'
              AND v.starttime <= c.landmark_time_6h
              AND COALESCE(
                      v.endtime,
                      c.landmark_time_6h + INTERVAL '1 second'
                  ) > c.icu_intime
        )::integer AS niv_interval_count_0_6h

    FROM eligible_24h AS c
    LEFT JOIN ventilation_intervals AS v
        ON v.stay_id = c.stay_id
    GROUP BY
        c.stay_id
),

-- ============================================================================
-- Tracheostomy QC
--
-- Tracheostomy alone is not active IMV, but is reported to allow auditing.
-- ============================================================================
tracheostomy_qc AS (
    SELECT
        c.stay_id,

        MAX(
            CASE
                WHEN v.ventilation_status = 'Tracheostomy'
                 AND v.starttime <= c.landmark_time_12h
                 AND COALESCE(
                         v.endtime,
                         c.landmark_time_12h + INTERVAL '1 second'
                     ) > c.landmark_time_12h
                THEN 1
                ELSE 0
            END
        )::integer AS tracheostomy_status_12h_qc,

        MAX(
            CASE
                WHEN v.ventilation_status = 'Tracheostomy'
                 AND v.starttime <= c.landmark_time_24h
                 AND COALESCE(
                         v.endtime,
                         c.landmark_time_24h + INTERVAL '1 second'
                     ) > c.landmark_time_24h
                THEN 1
                ELSE 0
            END
        )::integer AS tracheostomy_status_24h_qc

    FROM eligible_24h AS c
    LEFT JOIN ventilation_intervals AS v
        ON v.stay_id = c.stay_id
    GROUP BY
        c.stay_id
),

-- ============================================================================
-- Vasoactive-agent intervals overlapping ICU 0-6 h
--
-- The derived table also contains dobutamine and milrinone, but these are
-- explicitly excluded from the original descriptive vasopressor definition.
-- ============================================================================
vasopressor_intervals_0_6h AS MATERIALIZED (
    SELECT
        c.subject_id,
        c.stay_id,
        c.hadm_id,
        va.starttime,
        va.endtime,
        va.dopamine,
        va.epinephrine,
        va.norepinephrine,
        va.phenylephrine,
        va.vasopressin
    FROM eligible_24h AS c
    INNER JOIN mimiciv_derived.vasoactive_agent AS va
        ON va.stay_id = c.stay_id
       AND va.starttime <= c.landmark_time_6h
       AND COALESCE(
               va.endtime,
               c.landmark_time_6h + INTERVAL '1 second'
           ) > c.icu_intime
    WHERE
           COALESCE(va.dopamine, 0) > 0
        OR COALESCE(va.epinephrine, 0) > 0
        OR COALESCE(va.norepinephrine, 0) > 0
        OR COALESCE(va.phenylephrine, 0) > 0
        OR COALESCE(va.vasopressin, 0) > 0
),

vasopressor_features AS (
    SELECT
        c.stay_id,

        CASE
            WHEN COUNT(va.stay_id) > 0 THEN 1
            ELSE 0
        END::integer AS vasopressor_any_0_6h,

        MAX(
            CASE WHEN COALESCE(va.dopamine, 0) > 0
                 THEN 1 ELSE 0 END
        )::integer AS dopamine_any_0_6h_qc,

        MAX(
            CASE WHEN COALESCE(va.epinephrine, 0) > 0
                 THEN 1 ELSE 0 END
        )::integer AS epinephrine_any_0_6h_qc,

        MAX(
            CASE WHEN COALESCE(va.norepinephrine, 0) > 0
                 THEN 1 ELSE 0 END
        )::integer AS norepinephrine_any_0_6h_qc,

        MAX(
            CASE WHEN COALESCE(va.phenylephrine, 0) > 0
                 THEN 1 ELSE 0 END
        )::integer AS phenylephrine_any_0_6h_qc,

        MAX(
            CASE WHEN COALESCE(va.vasopressin, 0) > 0
                 THEN 1 ELSE 0 END
        )::integer AS vasopressin_any_0_6h_qc,

        MIN(
            GREATEST(va.starttime, c.icu_intime)
        ) AS vasopressor_first_time_0_6h,

        MAX(
            LEAST(
                COALESCE(va.endtime, c.landmark_time_6h),
                c.landmark_time_6h
            )
        ) AS vasopressor_last_time_0_6h,

        COUNT(va.stay_id)::integer
            AS vasopressor_interval_count_0_6h_qc

    FROM eligible_24h AS c
    LEFT JOIN vasopressor_intervals_0_6h AS va
        ON va.stay_id = c.stay_id
    GROUP BY
        c.stay_id
),

-- ============================================================================
-- Final one-row-per-stay support dataset
-- Merge into the first SQL output by stay_id (M12/M24 same risk set).
-- ============================================================================
final_support AS (
    SELECT
        c.subject_id,
        c.stay_id,
        c.hadm_id,
        c.landmark_hour,

        -- Primary model variables for the 12 h versus 24 h comparison
        COALESCE(imv.imv_status_12h, 0)::integer AS imv_status_12h,
        COALESCE(imv.imv_status_24h, 0)::integer AS imv_status_24h,

        -- Original descriptive variables only (revised evidence in module 11)
        COALESCE(niv.niv_any_0_6h, 0)::integer AS niv_any_0_6h,
        COALESCE(va.vasopressor_any_0_6h, 0)::integer
            AS vasopressor_any_0_6h,

        -- Cohort audit fields
        c.icu_intime,
        c.landmark_time_6h,
        c.landmark_time_12h,
        c.landmark_time_24h,
        c.baseline_bg_time,
        c.baseline_bg_position,
        c.baseline_hours_from_icu,
        c.baseline_ph,
        c.baseline_pco2,
        c.hospital_expire_flag,

        -- IMV audit/QC
        imv.imv_starttime_12h,
        imv.imv_endtime_12h,
        imv.imv_starttime_24h,
        imv.imv_endtime_24h,

        COALESCE(imv.imv_any_0_12h_qc, 0)::integer
            AS imv_any_0_12h_qc,
        COALESCE(imv.imv_any_0_24h_qc, 0)::integer
            AS imv_any_0_24h_qc,

        COALESCE(imv.imv_interval_count_0_12h_qc, 0)::integer
            AS imv_interval_count_0_12h_qc,
        COALESCE(imv.imv_interval_count_0_24h_qc, 0)::integer
            AS imv_interval_count_0_24h_qc,

        -- NIV audit/QC
        niv.niv_first_time_0_6h,
        niv.niv_last_time_0_6h,
        COALESCE(niv.niv_interval_count_0_6h, 0)::integer
            AS niv_interval_count_0_6h,

        -- Tracheostomy audit/QC
        COALESCE(trach.tracheostomy_status_12h_qc, 0)::integer
            AS tracheostomy_status_12h_qc,
        COALESCE(trach.tracheostomy_status_24h_qc, 0)::integer
            AS tracheostomy_status_24h_qc,

        -- Vasopressor audit/QC
        COALESCE(va.dopamine_any_0_6h_qc, 0)::integer
            AS dopamine_any_0_6h_qc,
        COALESCE(va.epinephrine_any_0_6h_qc, 0)::integer
            AS epinephrine_any_0_6h_qc,
        COALESCE(va.norepinephrine_any_0_6h_qc, 0)::integer
            AS norepinephrine_any_0_6h_qc,
        COALESCE(va.phenylephrine_any_0_6h_qc, 0)::integer
            AS phenylephrine_any_0_6h_qc,
        COALESCE(va.vasopressin_any_0_6h_qc, 0)::integer
            AS vasopressin_any_0_6h_qc,
        va.vasopressor_first_time_0_6h,
        va.vasopressor_last_time_0_6h,
        COALESCE(va.vasopressor_interval_count_0_6h_qc, 0)::integer
            AS vasopressor_interval_count_0_6h_qc,

        COUNT(*) OVER ()::integer AS cohort_n_qc

    FROM eligible_24h AS c
    LEFT JOIN imv_features AS imv
        ON imv.stay_id = c.stay_id
    LEFT JOIN niv_features AS niv
        ON niv.stay_id = c.stay_id
    LEFT JOIN tracheostomy_qc AS trach
        ON trach.stay_id = c.stay_id
    LEFT JOIN vasopressor_features AS va
        ON va.stay_id = c.stay_id
)

-- ============================================================================
-- Final output
-- ============================================================================
SELECT
    subject_id,
    stay_id,
    hadm_id,
    landmark_hour,

    -- Primary model variables
    imv_status_12h,
    imv_status_24h,

    -- Original descriptive variables only (revised evidence in module 11)
    niv_any_0_6h,
    vasopressor_any_0_6h,

    -- Cohort audit fields
    icu_intime,
    landmark_time_6h,
    landmark_time_12h,
    landmark_time_24h,
    baseline_bg_time,
    baseline_bg_position,
    baseline_hours_from_icu,
    baseline_ph,
    baseline_pco2,
    hospital_expire_flag,

    -- IMV audit/QC
    imv_starttime_12h,
    imv_endtime_12h,
    imv_starttime_24h,
    imv_endtime_24h,
    imv_any_0_12h_qc,
    imv_any_0_24h_qc,
    imv_interval_count_0_12h_qc,
    imv_interval_count_0_24h_qc,

    -- NIV audit/QC
    niv_first_time_0_6h,
    niv_last_time_0_6h,
    niv_interval_count_0_6h,

    -- Tracheostomy audit/QC
    tracheostomy_status_12h_qc,
    tracheostomy_status_24h_qc,

    -- Vasopressor audit/QC
    dopamine_any_0_6h_qc,
    epinephrine_any_0_6h_qc,
    norepinephrine_any_0_6h_qc,
    phenylephrine_any_0_6h_qc,
    vasopressin_any_0_6h_qc,
    vasopressor_first_time_0_6h,
    vasopressor_last_time_0_6h,
    vasopressor_interval_count_0_6h_qc,

    cohort_n_qc

FROM final_support
ORDER BY
    subject_id,
    stay_id;
