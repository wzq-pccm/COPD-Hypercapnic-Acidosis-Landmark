-- ============================================================================
-- 02 | eICU-CRD: Respiratory and circulatory support
-- Database: eICU-CRD v2.0 | PostgreSQL
-- Study: Comparative prognostic performance of later versus earlier clinical
-- information in ICU patients with COPD and documented hypercapnic acidosis.
--
-- Provenance: original EICU-02.txt. The local COPD diagnosis dictionary
-- predicate is replaced with the direct ICD predicate used in the final
-- revision modules (EICU-A through E-v2) and public module 01. All other
-- executable extraction rules, output aliases and ordering are retained.
-- Standalone: execute the complete WITH ... SELECT statement as one task.
-- No temporary tables from other modules are required.
--
-- Required relations (schema eicu_crd): diagnosis, patient, lab,
-- respiratorycharting, respiratorycare, medication, infusiondrug.
-- Historical import dependencies: lab.labnameid (100090 = pH, 100086 = PaCO2)
-- and medication.drugnameid (the original vasopressor code list). These are
-- retained for replication and may not exist in an unmodified eICU import.
-- A different import requires verified equivalent mappings. The final revised
-- treatment evidence in module 11 uses explicit drug-name matching, but that
-- does not justify changing this historical extraction or its QC targets.
-- No local diagnosis dictionary is queried.
--
-- Cohort: adult COPD-related index ICU stay, before blood-gas eligibility;
-- closest complete same-offset pH/PaCO2 pair during ICU -12 to +6 h (earlier
-- offset wins a tie); pH < 7.35 and PaCO2 > 45; original offset-based 24-h
-- eligibility. Arterial origin is not independently verified. Retain historical
-- age fallback and NULL discharge-offset handling.
--
-- Primary predictors: imv_status_12h and imv_status_24h. imv_status_6h is QC.
-- At each cutoff, use the latest explicit support state in the preceding 4 h
-- (IMV takes priority over NIV and NOT_IMV at the same offset); if no explicit
-- state exists, use a covering respiratoryCare interval, or a recent interval
-- start with unknown end, then recent invasive-airway evidence. Otherwise
-- code 0 and retain the no-direct-evidence QC flag. A 0 is not proof of no IMV.
-- Tracheostomy alone is not sufficient evidence of IMV. Current/prior interval
-- end offsets of zero are treated as missing. Retrospectively recorded intervals
-- and chart/entry offsets do not guarantee prospective availability at cutoff.
--
-- Historical descriptive variables: niv_any_0_6h and vasopressor_any_0_6h.
-- Neither enters the primary models. The original broad NIV CPAP/S-T mapping
-- and medication/infusion-record rules are retained, including their limitations
-- (e.g., ambiguous NIV terms and no positive-rate requirement for the original
-- infusion-drug flag). Recorded evidence is not proof of administered treatment.
-- NIV and IMV flags are not mutually exclusive. For revised Table 1 use module
-- 11 (EICU-E-v2) fields niv_documented_evidence_any_0_6h and
-- vaso_documented_evidence_any_0_6h; do not overwrite the legacy fields or the
-- primary IMV variables with entry-restricted proxies.
--
-- Output: one row per eligible 24-hour landmark ICU stay (32 columns).
-- Suggested local export: EICU-02.csv or EICU-02.xlsx, without a row limit.
-- Merge with module 01 by patientunitstayid, checking uniquepid and
-- patienthealthsystemstayid agreement. Do not append duplicate keys, landmark
-- or cohort-count columns to the merged data. Retain hospitalid for clustering.
-- QC targets from revision R0 (study snapshot; not forced by this SQL):
--   2,112 unique landmark stays/patients; IMV 12 h = 520, IMV 24 h = 453;
--   legacy NIV 0-6 h = 195; legacy vasopressor 0-6 h = 315.
--   Revised module 11 NIV = 736; revised vasopressor = 252 (different rules).
-- Recheck exact three-ID sets and per-stay IMV/legacy treatment values against
-- the original merged input before proceeding to R. This public rewrite has
-- not been rerun against the study database.
--
-- Data governance: outputs contain credentialed patient-level records.
-- Keep local exports, identifiers and intermediate data out of public repositories.
-- ============================================================================

WITH
settings AS (
    SELECT
        360::integer AS early_landmark_min,
        720::integer AS comparison_landmark_min,
        1440::integer AS updated_landmark_min,
        240::integer AS imv_status_lookback_min
),

-- ============================================================================
-- STEP 1. Identify COPD-related ICU stays using direct ICD codes.
-- COPD: ICD-9-CM 491.20 or ICD-10-CM J44.9.
-- AECOPD: ICD-9-CM 491.21 or ICD-10-CM J44.1.
-- Match at patientunitstayid level using the revision-module predicate.
-- No local diagnosis dictionary is queried.
-- ============================================================================
included_copd AS (
    SELECT DISTINCT
        dia.patientunitstayid
    FROM eicu_crd.diagnosis AS dia
    WHERE COALESCE(dia.icd9code, '')
      ~* E'(^|[^0-9A-Z])(491\\.20|J44\\.9|491\\.21|J44\\.1)([^0-9A-Z]|$)'
),

-- ============================================================================
-- STEP 2. Select one index ICU stay per unique patient before blood-gas eligibility.
-- Retain unitvisitnumber = 1 and the smallest eligible patientunitstayid.
-- Age 18-120; the historical rule maps nonnumeric or NULL age to 90.
-- ============================================================================
cohort AS (
    SELECT DISTINCT ON (pat.uniquepid)
        pat.uniquepid,
        pat.patienthealthsystemstayid,
        pat.patientunitstayid,
        pat.hospitalid,
        pat.gender,
        pat.age,
        CASE
            WHEN pat.age ~ '^[0-9]+$' THEN pat.age::integer
            ELSE 90
        END AS age_num,
        pat.unitvisitnumber,
        pat.unitdischargeoffset,
        pat.hospitaldischargeoffset,
        pat.unitdischargestatus,
        pat.hospitaldischargestatus
    FROM eicu_crd.patient AS pat
    INNER JOIN included_copd AS copd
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
        pat.patientunitstayid
),

-- ============================================================================
-- Same-offset paired pH and PaCO2
-- ============================================================================
abg_raw AS (
    SELECT
        lab.patientunitstayid,
        lab.labresultoffset,
        MAX(
            CASE WHEN lab.labnameid = 100090 THEN lab.labresult END
        ) AS ph,
        MAX(
            CASE WHEN lab.labnameid = 100086 THEN lab.labresult END
        ) AS paco2
    FROM eicu_crd.lab AS lab
    INNER JOIN cohort AS c
        ON c.patientunitstayid = lab.patientunitstayid
    WHERE lab.labnameid IN (100090, 100086)
      AND lab.labresult IS NOT NULL
    GROUP BY
        lab.patientunitstayid,
        lab.labresultoffset
),

abg_clean AS (
    SELECT
        patientunitstayid,
        labresultoffset,
        CASE WHEN ph BETWEEN 6.8 AND 7.8 THEN ph ELSE NULL END AS ph,
        CASE WHEN paco2 BETWEEN 10 AND 200 THEN paco2 ELSE NULL END AS paco2
    FROM abg_raw
),

-- ============================================================================
-- Baseline paired ABG: ICU -12 h to +6 h, closest to ICU admission
-- ============================================================================
baseline_abg AS (
    SELECT DISTINCT ON (c.patientunitstayid)
        c.uniquepid,
        c.patienthealthsystemstayid,
        c.patientunitstayid,
        c.hospitalid,
        c.gender,
        c.age,
        c.age_num,
        c.unitdischargeoffset,
        c.hospitaldischargeoffset,
        c.unitdischargestatus,
        c.hospitaldischargestatus,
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

baseline_acidosis AS (
    SELECT *
    FROM baseline_abg
    WHERE baseline_ph < 7.35
      AND baseline_paco2 > 45
),

-- ============================================================================
-- Eligible at 24-hour landmark
-- ============================================================================
eligible_24h AS MATERIALIZED (
    SELECT
        b.uniquepid,
        b.patienthealthsystemstayid,
        b.patientunitstayid,
        b.hospitalid,
        24::integer AS landmark_hour,
        s.early_landmark_min,
        s.comparison_landmark_min,
        s.updated_landmark_min,
        s.imv_status_lookback_min
    FROM baseline_acidosis AS b
    CROSS JOIN settings AS s
    WHERE b.unitdischargeoffset IS NOT NULL
      AND b.unitdischargeoffset > s.updated_landmark_min
      AND (
            b.hospitaldischargeoffset IS NULL
            OR b.hospitaldischargeoffset > s.updated_landmark_min
          )
),

eligible_stays AS (
    SELECT DISTINCT patientunitstayid
    FROM eligible_24h
),

-- ============================================================================
-- Respiratory charting events, restricted to ICU 0-24 h
-- ============================================================================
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
          ) BETWEEN 0 AND 1440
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
),

-- ============================================================================
-- Latest explicit support state in the 4 h preceding the 6 h landmark
-- ============================================================================
latest_resp_state_6h AS (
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
        END AS imv_niv_same_offset_overlap_qc
    FROM resp_state_at_offset AS r
    INNER JOIN eligible_24h AS e
        ON e.patientunitstayid = r.patientunitstayid
    WHERE r.offset_min BETWEEN
          (e.early_landmark_min - e.imv_status_lookback_min)
          AND e.early_landmark_min
    ORDER BY
        r.patientunitstayid,
        r.offset_min DESC
),

-- ============================================================================
-- Latest explicit support state in the 4 h preceding the 12 h landmark
-- Restricted to the preceding four hours by the original chart/entry-offset
-- convention. This does not establish actual real-time record availability.
-- ============================================================================
latest_resp_state_12h AS (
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
        END AS imv_niv_same_offset_overlap_qc
    FROM resp_state_at_offset AS r
    INNER JOIN eligible_24h AS e
        ON e.patientunitstayid = r.patientunitstayid
    WHERE r.offset_min BETWEEN
          (e.comparison_landmark_min - e.imv_status_lookback_min)
          AND e.comparison_landmark_min
    ORDER BY
        r.patientunitstayid,
        r.offset_min DESC
),

-- ============================================================================
-- Latest explicit support state in the 4 h preceding the 24 h landmark
-- ============================================================================
latest_resp_state_24h AS (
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
        END AS imv_niv_same_offset_overlap_qc
    FROM resp_state_at_offset AS r
    INNER JOIN eligible_24h AS e
        ON e.patientunitstayid = r.patientunitstayid
    WHERE r.offset_min BETWEEN
          (e.updated_landmark_min - e.imv_status_lookback_min)
          AND e.updated_landmark_min
    ORDER BY
        r.patientunitstayid,
        r.offset_min DESC
),

-- ============================================================================
-- respiratoryCare ventilation intervals.
-- ventendoffset = 0 is converted to NULL.
-- Both current and prior ventilation intervals are considered.
-- ============================================================================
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
),

respiratorycare_interval_status AS (
    SELECT
        e.patientunitstayid,

        MAX(
            CASE
                WHEN i.start_offset_min <= e.early_landmark_min
                 AND i.end_offset_min IS NOT NULL
                 AND i.end_offset_min >= e.early_landmark_min
                THEN 1
                WHEN i.start_offset_min BETWEEN
                     (e.early_landmark_min - e.imv_status_lookback_min)
                     AND e.early_landmark_min
                 AND i.end_offset_min IS NULL
                THEN 1
                ELSE 0
            END
        )::integer AS interval_supports_imv_6h,

        MAX(
            CASE
                WHEN i.start_offset_min <= e.comparison_landmark_min
                 AND i.end_offset_min IS NOT NULL
                 AND i.end_offset_min >= e.comparison_landmark_min
                THEN 1
                WHEN i.start_offset_min BETWEEN
                     (e.comparison_landmark_min - e.imv_status_lookback_min)
                     AND e.comparison_landmark_min
                 AND i.end_offset_min IS NULL
                THEN 1
                ELSE 0
            END
        )::integer AS interval_supports_imv_12h,

        MAX(
            CASE
                WHEN i.start_offset_min <= e.updated_landmark_min
                 AND i.end_offset_min IS NOT NULL
                 AND i.end_offset_min >= e.updated_landmark_min
                THEN 1
                WHEN i.start_offset_min BETWEEN
                     (e.updated_landmark_min - e.imv_status_lookback_min)
                     AND e.updated_landmark_min
                 AND i.end_offset_min IS NULL
                THEN 1
                ELSE 0
            END
        )::integer AS interval_supports_imv_24h

    FROM eligible_24h AS e
    LEFT JOIN valid_respiratorycare_intervals AS i
        ON i.patientunitstayid = e.patientunitstayid
    GROUP BY
        e.patientunitstayid
),

-- ============================================================================
-- Recent invasive-airway evidence.
-- Tracheostomy alone is excluded because it does not prove active ventilation.
-- ============================================================================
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
),

recent_invasive_airway_status AS (
    SELECT
        e.patientunitstayid,

        MAX(
            CASE
                WHEN a.offset_min BETWEEN
                     (e.early_landmark_min - e.imv_status_lookback_min)
                     AND e.early_landmark_min
                THEN 1 ELSE 0
            END
        )::integer AS recent_invasive_airway_6h,

        MAX(
            CASE
                WHEN a.offset_min BETWEEN
                     (e.comparison_landmark_min - e.imv_status_lookback_min)
                     AND e.comparison_landmark_min
                THEN 1 ELSE 0
            END
        )::integer AS recent_invasive_airway_12h,

        MAX(
            CASE
                WHEN a.offset_min BETWEEN
                     (e.updated_landmark_min - e.imv_status_lookback_min)
                     AND e.updated_landmark_min
                THEN 1 ELSE 0
            END
        )::integer AS recent_invasive_airway_24h,

        MAX(a.offset_min) FILTER (
            WHERE a.offset_min BETWEEN
                  (e.early_landmark_min - e.imv_status_lookback_min)
                  AND e.early_landmark_min
        )::integer AS invasive_airway_offset_6h,

        MAX(a.offset_min) FILTER (
            WHERE a.offset_min BETWEEN
                  (e.comparison_landmark_min - e.imv_status_lookback_min)
                  AND e.comparison_landmark_min
        )::integer AS invasive_airway_offset_12h,

        MAX(a.offset_min) FILTER (
            WHERE a.offset_min BETWEEN
                  (e.updated_landmark_min - e.imv_status_lookback_min)
                  AND e.updated_landmark_min
        )::integer AS invasive_airway_offset_24h

    FROM eligible_24h AS e
    LEFT JOIN invasive_airway_events AS a
        ON a.patientunitstayid = e.patientunitstayid
    GROUP BY
        e.patientunitstayid
),

-- ============================================================================
-- Final IMV status at 6 h, 12 h, and 24 h.
--
-- A latest explicit NIV/NOT_IMV state overrides interval or airway evidence.
-- This hierarchy prioritizes the latest recorded support state over interval
-- and airway evidence. The resulting status is a retrospective proxy.
-- ============================================================================
imv_status_features AS (
    SELECT
        e.patientunitstayid,

        CASE
            WHEN r6.support_state IN ('NIV', 'NOT_IMV') THEN 0
            WHEN r6.support_state = 'IMV' THEN 1
            WHEN COALESCE(iv.interval_supports_imv_6h, 0) = 1 THEN 1
            WHEN COALESCE(aw.recent_invasive_airway_6h, 0) = 1 THEN 1
            ELSE 0
        END::integer AS imv_status_6h,

        CASE
            WHEN r12.support_state IN ('NIV', 'NOT_IMV') THEN 0
            WHEN r12.support_state = 'IMV' THEN 1
            WHEN COALESCE(iv.interval_supports_imv_12h, 0) = 1 THEN 1
            WHEN COALESCE(aw.recent_invasive_airway_12h, 0) = 1 THEN 1
            ELSE 0
        END::integer AS imv_status_12h,

        CASE
            WHEN r24.support_state IN ('NIV', 'NOT_IMV') THEN 0
            WHEN r24.support_state = 'IMV' THEN 1
            WHEN COALESCE(iv.interval_supports_imv_24h, 0) = 1 THEN 1
            WHEN COALESCE(aw.recent_invasive_airway_24h, 0) = 1 THEN 1
            ELSE 0
        END::integer AS imv_status_24h,

        CASE
            WHEN r6.support_state IS NOT NULL
                THEN 'latest_respchart_state'
            WHEN COALESCE(iv.interval_supports_imv_6h, 0) = 1
                THEN 'respiratorycare_interval'
            WHEN COALESCE(aw.recent_invasive_airway_6h, 0) = 1
                THEN 'recent_invasive_airway'
            ELSE 'no_active_imv_evidence'
        END AS imv_status_source_6h,

        CASE
            WHEN r12.support_state IS NOT NULL
                THEN 'latest_respchart_state'
            WHEN COALESCE(iv.interval_supports_imv_12h, 0) = 1
                THEN 'respiratorycare_interval'
            WHEN COALESCE(aw.recent_invasive_airway_12h, 0) = 1
                THEN 'recent_invasive_airway'
            ELSE 'no_active_imv_evidence'
        END AS imv_status_source_12h,

        CASE
            WHEN r24.support_state IS NOT NULL
                THEN 'latest_respchart_state'
            WHEN COALESCE(iv.interval_supports_imv_24h, 0) = 1
                THEN 'respiratorycare_interval'
            WHEN COALESCE(aw.recent_invasive_airway_24h, 0) = 1
                THEN 'recent_invasive_airway'
            ELSE 'no_active_imv_evidence'
        END AS imv_status_source_24h,

        r6.support_state AS latest_support_state_6h_qc,
        r6.evidence_offset_min AS imv_evidence_offset_6h,
        r12.support_state AS latest_support_state_12h_qc,
        r12.evidence_offset_min AS imv_evidence_offset_12h,
        r24.support_state AS latest_support_state_24h_qc,
        r24.evidence_offset_min AS imv_evidence_offset_24h,

        COALESCE(r6.imv_niv_same_offset_overlap_qc, 0)::integer
            AS imv_niv_same_offset_overlap_6h_qc,
        COALESCE(r12.imv_niv_same_offset_overlap_qc, 0)::integer
            AS imv_niv_same_offset_overlap_12h_qc,
        COALESCE(r24.imv_niv_same_offset_overlap_qc, 0)::integer
            AS imv_niv_same_offset_overlap_24h_qc,

        CASE
            WHEN r6.support_state IS NULL
             AND COALESCE(iv.interval_supports_imv_6h, 0) = 0
             AND COALESCE(aw.recent_invasive_airway_6h, 0) = 0
            THEN 1 ELSE 0
        END::integer AS no_direct_imv_status_evidence_6h_qc,

        CASE
            WHEN r12.support_state IS NULL
             AND COALESCE(iv.interval_supports_imv_12h, 0) = 0
             AND COALESCE(aw.recent_invasive_airway_12h, 0) = 0
            THEN 1 ELSE 0
        END::integer AS no_direct_imv_status_evidence_12h_qc,

        CASE
            WHEN r24.support_state IS NULL
             AND COALESCE(iv.interval_supports_imv_24h, 0) = 0
             AND COALESCE(aw.recent_invasive_airway_24h, 0) = 0
            THEN 1 ELSE 0
        END::integer AS no_direct_imv_status_evidence_24h_qc

    FROM eligible_24h AS e
    LEFT JOIN latest_resp_state_6h AS r6
        ON r6.patientunitstayid = e.patientunitstayid
    LEFT JOIN latest_resp_state_12h AS r12
        ON r12.patientunitstayid = e.patientunitstayid
    LEFT JOIN latest_resp_state_24h AS r24
        ON r24.patientunitstayid = e.patientunitstayid
    LEFT JOIN respiratorycare_interval_status AS iv
        ON iv.patientunitstayid = e.patientunitstayid
    LEFT JOIN recent_invasive_airway_status AS aw
        ON aw.patientunitstayid = e.patientunitstayid
),

-- ============================================================================
-- Historical NIV records (retained for original-data reconstruction and QC)
--
-- This block uses the original broad NIV label/value mapping:
--   label/value indicating non-invasive ventilation, BiPAP, Bi-PAP, CPAP,
--   AVAPS, S/T, facial BiPAP mask, or nasal BiPAP mask.
--
-- The study-specific observation window remains ICU 0-6 h.
-- NIV is descriptive only and remains non-mutually-exclusive with IMV:
-- a patient who receives NIV and subsequently escalates to IMV can have both
-- niv_any_0_6h = 1 and imv_status_6h = 1.
-- ============================================================================
niv_events_table1 AS MATERIALIZED (
    SELECT
        r.patientunitstayid,
        r.offset_min,
        r.label,
        r.value
    FROM respchart_events AS r
    WHERE
        (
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
),

niv_0_6h_features AS (
    SELECT
        e.patientunitstayid,

        MAX(
            CASE
                WHEN n.offset_min BETWEEN 0 AND e.early_landmark_min
                THEN 1
                ELSE 0
            END
        )::integer AS niv_any_0_6h,

        COUNT(*) FILTER (
            WHERE n.offset_min BETWEEN 0 AND e.early_landmark_min
        )::integer AS niv_record_count_0_6h,

        MIN(n.offset_min) FILTER (
            WHERE n.offset_min BETWEEN 0 AND e.early_landmark_min
        )::integer AS niv_first_offset_0_6h,

        MAX(n.offset_min) FILTER (
            WHERE n.offset_min BETWEEN 0 AND e.early_landmark_min
        )::integer AS niv_last_offset_0_6h

    FROM eligible_24h AS e
    LEFT JOIN niv_events_table1 AS n
        ON n.patientunitstayid = e.patientunitstayid
    GROUP BY
        e.patientunitstayid
),

-- ============================================================================
-- Vasopressor medication source
-- ============================================================================
vasopressor_medication_events AS MATERIALIZED (
    SELECT
        m.patientunitstayid,
        m.drugstartoffset::integer AS start_offset_min,
        NULLIF(m.drugstopoffset, 0)::integer AS stop_offset_min,
        LOWER(COALESCE(m.drugname, '')) AS drugname,
        m.drugnameid
    FROM eicu_crd.medication AS m
    INNER JOIN eligible_stays AS es
        ON es.patientunitstayid = m.patientunitstayid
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
      AND LOWER(COALESCE(m.drugname, '')) NOT LIKE '%milrinone%'
),

-- ============================================================================
-- Historical medication-record vasopressor evidence during ICU 0-6 h.
--
-- Known interval: interval must overlap 0-360 min.
-- Missing stop: start itself must occur within 0-360 min.
-- ============================================================================
vasopressor_medication_0_6h AS (
    SELECT
        e.patientunitstayid,
        MAX(
            CASE
                WHEN vm.stop_offset_min IS NOT NULL
                 AND vm.start_offset_min <= e.early_landmark_min
                 AND vm.stop_offset_min >= 0
                THEN 1
                WHEN vm.stop_offset_min IS NULL
                 AND vm.start_offset_min BETWEEN 0 AND e.early_landmark_min
                THEN 1
                ELSE 0
            END
        )::integer AS vasopressor_medication_any_0_6h
    FROM eligible_24h AS e
    LEFT JOIN vasopressor_medication_events AS vm
        ON vm.patientunitstayid = e.patientunitstayid
    GROUP BY
        e.patientunitstayid
),

-- ============================================================================
-- Vasopressor infusionDrug source.
-- infusionDrug is treated as a time-point observation.
-- ============================================================================
vasopressor_infusion_events AS MATERIALIZED (
    SELECT
        id.patientunitstayid,
        id.infusionoffset::integer AS infusion_offset_min,
        LOWER(COALESCE(id.drugname, '')) AS drugname
    FROM eicu_crd.infusiondrug AS id
    INNER JOIN eligible_stays AS es
        ON es.patientunitstayid = id.patientunitstayid
    WHERE id.infusionoffset IS NOT NULL
      AND (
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
      AND LOWER(COALESCE(id.drugname, '')) NOT LIKE '%milrinone%'
),

vasopressor_infusion_0_6h AS (
    SELECT
        e.patientunitstayid,
        MAX(
            CASE
                WHEN vi.infusion_offset_min
                     BETWEEN 0 AND e.early_landmark_min
                THEN 1 ELSE 0
            END
        )::integer AS vasopressor_infusion_any_0_6h,
        COUNT(*) FILTER (
            WHERE vi.infusion_offset_min
                  BETWEEN 0 AND e.early_landmark_min
        )::integer AS vasopressor_infusion_record_count_0_6h
    FROM eligible_24h AS e
    LEFT JOIN vasopressor_infusion_events AS vi
        ON vi.patientunitstayid = e.patientunitstayid
    GROUP BY
        e.patientunitstayid
),

vasopressor_0_6h_features AS (
    SELECT
        e.patientunitstayid,
        CASE
            WHEN COALESCE(vm.vasopressor_medication_any_0_6h, 0) = 1
              OR COALESCE(vi.vasopressor_infusion_any_0_6h, 0) = 1
            THEN 1 ELSE 0
        END::integer AS vasopressor_any_0_6h,
        COALESCE(
            vm.vasopressor_medication_any_0_6h,
            0
        )::integer AS vasopressor_medication_any_0_6h,
        COALESCE(
            vi.vasopressor_infusion_any_0_6h,
            0
        )::integer AS vasopressor_infusion_any_0_6h,
        COALESCE(
            vi.vasopressor_infusion_record_count_0_6h,
            0
        )::integer AS vasopressor_infusion_record_count_0_6h
    FROM eligible_24h AS e
    LEFT JOIN vasopressor_medication_0_6h AS vm
        ON vm.patientunitstayid = e.patientunitstayid
    LEFT JOIN vasopressor_infusion_0_6h AS vi
        ON vi.patientunitstayid = e.patientunitstayid
),

-- ============================================================================
-- Final patient-level support dataset
-- ============================================================================
final_support AS (
    SELECT
        e.uniquepid,
        e.patienthealthsystemstayid,
        e.patientunitstayid,
        e.hospitalid,
        e.landmark_hour,

        -- IMV status variables. The primary 24-hour landmark comparison uses
        -- imv_status_12h versus imv_status_24h; 6h is retained for audit.
        imv.imv_status_6h,
        imv.imv_status_12h,
        imv.imv_status_24h,

        -- Historical descriptive variables (not model predictors)
        COALESCE(niv.niv_any_0_6h, 0)::integer AS niv_any_0_6h,
        COALESCE(va.vasopressor_any_0_6h, 0)::integer
            AS vasopressor_any_0_6h,

        -- IMV audit/QC
        imv.imv_status_source_6h,
        imv.imv_status_source_12h,
        imv.imv_status_source_24h,
        imv.latest_support_state_6h_qc,
        imv.imv_evidence_offset_6h,
        imv.latest_support_state_12h_qc,
        imv.imv_evidence_offset_12h,
        imv.latest_support_state_24h_qc,
        imv.imv_evidence_offset_24h,
        imv.imv_niv_same_offset_overlap_6h_qc,
        imv.imv_niv_same_offset_overlap_12h_qc,
        imv.imv_niv_same_offset_overlap_24h_qc,
        imv.no_direct_imv_status_evidence_6h_qc,
        imv.no_direct_imv_status_evidence_12h_qc,
        imv.no_direct_imv_status_evidence_24h_qc,

        -- NIV audit/QC
        COALESCE(niv.niv_record_count_0_6h, 0)::integer
            AS niv_record_count_0_6h,
        niv.niv_first_offset_0_6h,
        niv.niv_last_offset_0_6h,

        -- Vasopressor audit/QC
        COALESCE(va.vasopressor_medication_any_0_6h, 0)::integer
            AS vasopressor_medication_any_0_6h,
        COALESCE(va.vasopressor_infusion_any_0_6h, 0)::integer
            AS vasopressor_infusion_any_0_6h,
        COALESCE(va.vasopressor_infusion_record_count_0_6h, 0)::integer
            AS vasopressor_infusion_record_count_0_6h

    FROM eligible_24h AS e
    LEFT JOIN imv_status_features AS imv
        ON imv.patientunitstayid = e.patientunitstayid
    LEFT JOIN niv_0_6h_features AS niv
        ON niv.patientunitstayid = e.patientunitstayid
    LEFT JOIN vasopressor_0_6h_features AS va
        ON va.patientunitstayid = e.patientunitstayid
)

-- ============================================================================
-- Final output
-- ============================================================================
SELECT
    uniquepid,
    patienthealthsystemstayid,
    patientunitstayid,
    hospitalid,
    landmark_hour,
    COUNT(*) OVER ()::integer AS cohort_n_qc,

    -- IMV status variables. Primary paired comparison: 12h versus 24h.
    imv_status_6h,
    imv_status_12h,
    imv_status_24h,

    -- Historical descriptive variables (not the revised Table 1 values)
    niv_any_0_6h,
    vasopressor_any_0_6h,

    -- Quality-control variables
    imv_status_source_6h,
    imv_status_source_12h,
    imv_status_source_24h,
    latest_support_state_6h_qc,
    imv_evidence_offset_6h,
    latest_support_state_12h_qc,
    imv_evidence_offset_12h,
    latest_support_state_24h_qc,
    imv_evidence_offset_24h,
    imv_niv_same_offset_overlap_6h_qc,
    imv_niv_same_offset_overlap_12h_qc,
    imv_niv_same_offset_overlap_24h_qc,
    no_direct_imv_status_evidence_6h_qc,
    no_direct_imv_status_evidence_12h_qc,
    no_direct_imv_status_evidence_24h_qc,

    niv_record_count_0_6h,
    niv_first_offset_0_6h,
    niv_last_offset_0_6h,

    vasopressor_medication_any_0_6h,
    vasopressor_infusion_any_0_6h,
    vasopressor_infusion_record_count_0_6h

FROM final_support
ORDER BY
    uniquepid,
    patienthealthsystemstayid,
    patientunitstayid;
