# ============================================================================
# R3_Severity_Score_Benchmarks.R | Public analysis code
# Comparative prognostic performance of later versus earlier clinical information
# in ICU patients with COPD and documented hypercapnic acidosis.
# R3: retrospective first-day severity-score benchmarks (Supplementary Table S10).
# Original analysis: R3_SEVERITY_BENCHMARKS_20261130_v1.
# Run R00, R0 and formal R2 first (R1 is descriptive and not a computational
# dependency). Run from the repository root or set COPD_PROJECT_ROOT explicitly.
# Input: R0_PASS.txt, MIMIC_master.rds, EICU_master.rds, formal R2 completion/status
# markers, and R2_primary_bundle.rds. A smoke-test bundle is not eligible.
# Scores: SAPS II (primary), OASIS (additional), full six-organ SOFA (supplementary).
# Fit score-specific logistic risk mappings in MIMIC-IV for the study endpoint;
# freeze them for eICU. No new MICE or ridge fit. Use original R2 model metrics
# and replay the original patient/hospital bootstrap samples with the same RNG,
# seeds and ordering; check all 700 resample event rates against R2.
# Missing component points may contribute zero to the original score totals;
# presence of points does not establish availability of underlying measurements.
# Nominal first-day inputs do not establish real-time availability at 24 h.
# Output: R3_RESULTS.xlsx, Tables/*.csv, Private/R3_score_bundle.rds, status files.
# The script contains its own original metric helpers; no extra engine to source.
# Keep all outputs private until disclosure review; never share patient-level RDS.
# Expected counts and score statistics are QC targets, never substituted values.
# Public changes: portable paths, no automatic package installation, environment
# notice, formal R2 status validation and input hash protection. Statistical
# definitions, score mappings, bootstrap, original QC and table schemas retained.
# ============================================================================

PROJECT_ROOT <- normalizePath(Sys.getenv("COPD_PROJECT_ROOT", unset = "."),
                              winslash = "/", mustWork = TRUE)
results_root <- Sys.getenv("COPD_RESULTS_DIR", unset = file.path(PROJECT_ROOT, "results_private"))
r0_dir <- Sys.getenv("COPD_REVISION_R0_DIR", unset = file.path(results_root, "R0_Data_QC"))
# Use the same final R2 path as the public R2 script. Preserve the legacy
# R3-specific exact-directory override for users who explicitly set it.
r2_default <- Sys.getenv("COPD_REVISION_R2_DIR", unset = "")
if (!nzchar(r2_default)) r2_default <- file.path(results_root, "R2_Primary_Model")
r2_dir <- Sys.getenv("COPD_R3_R2_INPUT_DIR", unset = r2_default)
out_dir <- Sys.getenv("COPD_R3_OUTPUT_DIR", unset =
  Sys.getenv("COPD_REVISION_R3_DIR", unset = file.path(results_root, "R3_Severity_Scores")))
if (!nzchar(r0_dir) || !nzchar(r2_dir) || !nzchar(out_dir)) stop("R3 directories must not be empty")
dir.create(out_dir,recursive=TRUE,showWarnings=FALSE)
if(!dir.exists(out_dir)) stop("Cannot create R3 output directory: ",out_dir)
if(normalizePath(out_dir,winslash="/",mustWork=TRUE) %in%
   normalizePath(c(r0_dir,r2_dir),winslash="/",mustWork=FALSE)) stop("Output must not be an input folder")
for(f in c("R3_PASS.txt","R3_FAILED.txt","R3_COMPLETE.txt")) {
  p <- file.path(out_dir,f)
  if(file.exists(p) && unlink(p)!=0L) stop("Cannot remove stale status: ",p)
}
# Do not delete or overwrite any R0/R2 input. Preserve user RStudio workspace.
r3_main <- function() {
  start_time <- Sys.time()
  old_options <- options(stringsAsFactors=FALSE,warn=1)
  old_rng <- RNGkind()
  on.exit({options(old_options);do.call(RNGkind,as.list(old_rng))},add=TRUE)
  packages <- c("pROC","PRROC","openxlsx")
  missing_packages <- packages[!vapply(packages,requireNamespace,logical(1),quietly=TRUE)]
  if(length(missing_packages)) stop("Missing R packages: ",paste(missing_packages,collapse=", "),
    ". Install the documented versions before running R3; no automatic installation or upgrade is performed.")
  reference_packages <- c(pROC="1.19.0.1",PRROC="1.4",openxlsx="4.2.8.1")
  actual_packages <- vapply(packages,function(p)as.character(utils::packageVersion(p)),character(1))
  version_differences <- names(reference_packages)[actual_packages[names(reference_packages)]!=reference_packages]
  if(as.character(getRversion())!="4.6.0" || length(version_differences))
    message("Historical R3 environment differs: R=",getRversion(),"; differing packages=",
      paste(version_differences,collapse=", "),". Review RUNTIME and reproduction QC.")
  version <- "R3_SEVERITY_BENCHMARKS_20261130_v1"
  msg <- function(...) cat(format(Sys.time(),"%H:%M:%S")," | ",...,"\n",sep="")
  tables_dir <- file.path(out_dir,"Tables")
  private_dir <- file.path(out_dir,"Private")
  for(d in c(tables_dir,private_dir)) dir.create(d,recursive=TRUE,showWarnings=FALSE)
  qc <- data.frame(check=character(),status=character(),detail=character(),stringsAsFactors=FALSE)
  check <- function(label,condition,detail="") {
    ok <- isTRUE(condition)
    qc <<- rbind(qc,data.frame(check=label,status=if(ok) "PASS" else "FAIL",detail=as.character(detail)))
    if(!ok) {
      write.csv(qc,file.path(out_dir,"R3_QC_partial.csv"),row.names=FALSE,na="")
      stop(label,if(nzchar(detail)) paste0(": ",detail) else "",call.=FALSE)
    }
    invisible(TRUE)
  }
  require_cols <- function(d,cols,tag) {
    missing <- setdiff(cols,names(d))
    check(paste(tag,"required columns"),length(missing)==0L,paste(missing,collapse=", "))
  }
  nnum <- function(x) {
    if(is.factor(x)) x <- as.character(x)
    suppressWarnings(as.numeric(x))
  }
  same_num <- function(x,y,tol=1e-8) {
    identical(dim(x),dim(y)) && length(x)==length(y) &&
      all(is.finite(x)) && all(is.finite(y)) && max(abs(x-y))<=tol
  }
  quant <- function(x,p) {
    if(any(!is.finite(x))) stop("Nonfinite bootstrap statistic")
    as.numeric(quantile(x,probs=p,names=FALSE,type=6)) # identical to R2 quantile_safe
  }

  # Exact R2 probability metric definitions (copied from supplied R2 script).
  clip_prob <- function(p, eps = 1e-6) {
    p <- as.numeric(p)
    p[p < eps] <- eps
    p[p > 1 - eps] <- 1 - eps
    p
  }
  
  calc_metrics <- function(y_true, pred_prob) {
    y_true <- as.integer(y_true)
    pred_prob <- clip_prob(pred_prob)
    keep <- !is.na(y_true) & !is.na(pred_prob)
    y_true <- y_true[keep]
    pred_prob <- pred_prob[keep]
  
    prevalence <- mean(y_true == 1L)
    brier <- mean((pred_prob - y_true)^2)
    null_brier <- prevalence * (1 - prevalence)
  
    if (length(unique(y_true)) < 2L) {
      return(c(
        AUC = NA_real_,
        AUPRC = NA_real_,
        Brier = brier,
        Scaled_Brier = ifelse(null_brier > 0, 1 - brier / null_brier, NA_real_),
        Calibration_intercept = NA_real_,
        Calibration_slope = NA_real_,
        Observed_event_rate = prevalence,
        Mean_predicted_risk = mean(pred_prob),
        O_E_ratio = ifelse(sum(pred_prob) > 0, sum(y_true) / sum(pred_prob), NA_real_)
      ))
    }
  
    roc_obj <- pROC::roc(y_true, pred_prob, quiet = TRUE, direction = "<")
    auc_value <- as.numeric(pROC::auc(roc_obj))
  
    pr_obj <- PRROC::pr.curve(
      scores.class0 = pred_prob[y_true == 1L],
      scores.class1 = pred_prob[y_true == 0L],
      curve = FALSE
    )
  
    logit_pred <- qlogis(pred_prob)
  
    cal_intercept <- tryCatch({
      fit_i <- glm(y_true ~ offset(logit_pred), family = binomial())
      as.numeric(coef(fit_i)[1])
    }, error = function(e) NA_real_)
  
    cal_slope <- tryCatch({
      fit_s <- glm(y_true ~ logit_pred, family = binomial())
      as.numeric(coef(fit_s)[2])
    }, error = function(e) NA_real_)
  
    c(
      AUC = auc_value,
      AUPRC = pr_obj$auc.integral,
      Brier = brier,
      Scaled_Brier = ifelse(null_brier > 0, 1 - brier / null_brier, NA_real_),
      Calibration_intercept = cal_intercept,
      Calibration_slope = cal_slope,
      Observed_event_rate = prevalence,
      Mean_predicted_risk = mean(pred_prob),
      O_E_ratio = ifelse(sum(pred_prob) > 0, sum(y_true) / sum(pred_prob), NA_real_)
    )
  }

  # Rank-based discrimination of the raw integer score, no probability clipping.
  raw_discrimination <- function(y,s) {
    stopifnot(length(y)==length(s),all(is.finite(s)),all(y %in% c(0,1)),length(unique(y))==2L)
    c(AUC=as.numeric(pROC::auc(pROC::roc(y,s,direction="<",quiet=TRUE))),
      AUPRC=PRROC::pr.curve(scores.class0=s[y==1L],scores.class1=s[y==0L],curve=FALSE)$auc.integral)
  }
  # One unpenalized logistic regression per conventional score, endpoint-specific.
  # No external outcomes used to estimate or recalibrate these mappings.
  fit_score <- function(y,s) {
    f <- glm(y~s,family=binomial(),data=data.frame(y=y,s=s))
    co <- unname(coef(f))
    if(!isTRUE(f$converged)||length(co)!=2L||any(!is.finite(co))||co[2]<=0)
      stop("Score-to-risk mapping failed to converge or had nonpositive slope")
    co
  }
  score_prob <- function(co,s) clip_prob(plogis(co[1]+co[2]*s))

  msg("Step 1/7: verify R0/R2 provenance and align all patients")
  r0_pass <- file.path(r0_dir,"R0_PASS.txt")
  r2_complete <- file.path(r2_dir,"R2_COMPLETE.txt")
  r2_pass <- file.path(r2_dir,"R2_PASS.txt")
  r2_review <- file.path(r2_dir,"R2_REVIEW.txt")
  paths <- c(MIMIC=file.path(r0_dir,"MIMIC_master.rds"),EICU=file.path(r0_dir,"EICU_master.rds"))
  bundle_path <- file.path(r2_dir,"R2_primary_bundle.rds")
  check("R0 PASS marker",file.exists(r0_pass)&&identical(readLines(r0_pass,n=1L,warn=FALSE),"R0 PASS"))
  check("Formal R2 completion marker",file.exists(r2_complete)&&grepl("^R2 COMPUTATION COMPLETE",readLines(r2_complete,n=1L,warn=FALSE)))
  check("R2 status valid",xor(file.exists(r2_pass),file.exists(r2_review))&&!file.exists(file.path(r2_dir,"R2_FAILED.txt")))
  # Do not accept a stale or smoke-only run as a formal result.
  active_status <- if(file.exists(r2_pass)) r2_pass else r2_review
  expected_status <- if(file.exists(r2_pass)) "R2 PASS" else "R2 REVIEW"
  check("Formal R2 status marker content",identical(readLines(active_status,n=1L,warn=FALSE),expected_status)&&
        !file.exists(file.path(r2_dir,"R2_SMOKE_COMPLETE.txt")))
  check("Input RDS files exist",all(file.exists(c(paths,bundle_path))))
  input_paths <- c(paths,R2=bundle_path)
  input_md5 <- as.character(tools::md5sum(input_paths))
  check("All R0/R2 input hashes readable",length(input_md5)==3L&&!anyNA(input_md5))
  r2 <- readRDS(bundle_path)
  cfg <- r2$configuration
  check("R2 formal version and analysis settings",identical(cfg$version,"R2_PRIMARY_REPRODUCTION_20261130_v1")&&
        identical(cfg$mode,"final")&&cfg$primary_landmark==24L&&identical(cfg$outcome_var,"death_28d_after_landmark")&&
        cfg$mice_m==20L&&cfg$n_boot_internal==200L&&cfg$n_boot_external==500L&&
        isFALSE(cfg$mice_include_outcome_in_mimic)&&isFALSE(cfg$mice_include_outcome_in_eicu)&&isFALSE(cfg$primary_external_recalibration))
  check("R2 R0 source MD5 identical",identical(as.character(tools::md5sum(paths)),as.character(cfg$run_signature$source_md5)))
  # R3 independently verifies original metrics and resample event rates below.
  # Report differing metric-package versions instead of silently upgrading them.
  if(!is.null(cfg$run_signature$packages)) {
    metric_pkgs <- intersect(c("pROC","PRROC"),names(cfg$run_signature$packages))
    drift <- metric_pkgs[actual_packages[metric_pkgs]!=as.character(cfg$run_signature$packages[metric_pkgs])]
    if(length(drift)) message("R3/R2 metric-package version differences: ",paste(drift,collapse=", "),
      ". Original metric replay checks remain mandatory.")
  }
  # Accept the one already reviewed historical rounding discrepancy ONLY.
  if(file.exists(r2_review)) {
    rr <- r2$replication
    bad <- rr[rr$status!="PASS",,drop=FALSE]
    check("R2 REVIEW: only audited historical rounding discrepancy",nrow(bad)==1L&&
          identical(as.character(bad$dataset),"eICU-CRD")&&identical(as.character(bad$model),"M24_L24")&&
          identical(as.character(bad$metric),"Brier")&&isTRUE(bad$point_rounding_match)&&
          abs(bad$upper_95CI-0.0994711377777581)<1e-8&&all(r2$replication_delta$status=="PASS"),
          "Previously reviewed 24-h eICU Brier CI upper bound rounds to 0.099, not 0.100")
  } else check("R2 historical replication PASS",all(r2$replication$status=="PASS")&&all(r2$replication_delta$status=="PASS"))
  check("R2 all original bootstrap iterations available",identical(as.integer(r2$internal_success_iterations),seq_len(200L))&&
        identical(as.integer(r2$external_success_iterations),seq_len(500L)))
  check("R2 RNG specification",identical(as.character(cfg$run_signature$RNG),c("L'Ecuyer-CMRG","Inversion","Rejection")))
  RNGkind("L'Ecuyer-CMRG",normal.kind="Inversion",sample.kind="Rejection")
  seed <- cfg$seed_main
  check("R2 original seed",seed==20260724L)
  # Validate using the full three-key identities and explicitly align to R2
  # prediction order, because that order determines bootstrap draws.
  load_cohort <- function(db,expected_n,expected_p,expected_deaths,keys,pred,cols) {
    d <- readRDS(paths[[db]])
    check(paste(db,"R0 dimensions and metadata"),is.data.frame(d)&&nrow(d)==expected_n&&ncol(d)==expected_p&&
          !anyDuplicated(names(d))&&identical(attr(d,"R0_version"),"R0_FINAL_SCHEMA_20261129_v1")&&
          identical(attr(d,"cohort"),db)&&identical(attr(d,"outcome_var"),cfg$outcome_var))
    require_cols(d,c(keys,cfg$outcome_var,"landmark_hour",cols,if(db=="EICU") "hospitalid"),db)
    require_cols(pred,c(keys,"landmark_hour","y_true",if(db=="EICU") "hospitalid"),paste(db,"R2 predictions"))
    key <- function(z) do.call(paste,c(lapply(z[keys],as.character),sep="|"))
    check(paste(db,"unique complete keys"),!anyNA(d[keys])&&!anyNA(pred[keys])&&
          !anyDuplicated(key(d))&&!anyDuplicated(key(pred))&&nrow(pred)==expected_n)
    ix <- match(key(pred),key(d))
    check(paste(db,"exact R0-R2 cohort membership"),!anyNA(ix)&&length(unique(ix))==expected_n)
    d <- d[ix,,drop=FALSE]
    y <- nnum(d[[cfg$outcome_var]])
    check(paste(db,"outcome and landmark aligned"),all(y %in% c(0,1))&&sum(y)==expected_deaths&&
          same_num(y,nnum(pred$y_true))&&all(nnum(d$landmark_hour)==24)&&all(nnum(pred$landmark_hour)==24))
    if(db=="EICU") check("External hospital IDs aligned",!anyNA(d$hospitalid)&&
          identical(as.character(nnum(d$hospitalid)),as.character(nnum(pred$hospitalid)))&&length(unique(nnum(d$hospitalid)))==172L)
    list(data=d,y=as.integer(y),pred=pred)
  }
  score_names <- c("SAPS_II","OASIS","SOFA")
  primary_models <- c("M12_L24","M24_L24")
  model_names <- c(primary_models,score_names)
  metric_names <- c("AUC","AUPRC","Brier","Scaled_Brier","Calibration_intercept","Calibration_slope",
                    "Observed_event_rate","Mean_predicted_risk","O_E_ratio")
  primary_metric_names <- c("AUC","AUPRC","Brier","Scaled_Brier")
  fields <- list(MIMIC=c(SAPS_II="b__sapsii",OASIS="b__oasis",SOFA="b__sofa"),
                 EICU=c(SAPS_II="b__sapsii_recalculated",OASIS="b__oasis_local_total",SOFA="b__full_sofa_recalculated"))
  comp <- list(
    MIMIC=list(SAPS_II=paste0("b__sapsii_",c("age","hr","sysbp","temp","pao2fio2","uo","bun","wbc","potassium","sodium","bicarbonate","bilirubin","gcs","comorbidity","admissiontype"),"_score"),
      OASIS=paste0("b__oasis_",c("age","preiculos","gcs","heart_rate","mbp","resp_rate","temp","urineoutput","mechvent","electivesurgery"),"_score"),
      SOFA=paste0("b__sofa_",c("respiration","coagulation","liver","cardiovascular","cns","renal"))),
    EICU=list(SAPS_II=paste0("b__saps_",c("age","hr","sbp","temp","pf","uo","bun","wbc","k","na","hco3","bili","gcs","comorb","admission"),"_points"),
      OASIS=paste0("b__",c("pre_icu_los","age","gcs","heartrate","map","respiratoryrate","temperature","urineoutput","vent","electivesurgery"),"_oasis"),
      SOFA=paste0("b__sofa_",c("respiratory","coag","liver","cardio","cns","renal"),"_points")))
  mm <- load_cohort("MIMIC",1009L,723L,201L,c("subject_id","hadm_id","stay_id"),r2$mimic_predictions,
                    c(fields$MIMIC,unlist(comp$MIMIC,use.names=FALSE)))
  ee <- load_cohort("EICU",2112L,1147L,249L,c("uniquepid","patienthealthsystemstayid","patientunitstayid"),r2$eicu_predictions,
                    c(fields$EICU,unlist(comp$EICU,use.names=FALSE)))
  yM <- mm$y; yE <- ee$y
  score_matrix <- function(d,db) {
    x <- do.call(cbind,lapply(fields[[db]],function(v)nnum(d[[v]])))
    colnames(x) <- score_names
    x
  }
  sM <- score_matrix(mm$data,"MIMIC"); sE <- score_matrix(ee$data,"EICU")
  get_pred <- function(z,cols) {
    require_cols(z,cols,"R2 predictions")
    mat <- do.call(cbind,lapply(cols,function(v)nnum(z[[v]])))
    colnames(mat) <- primary_models
    check("R2 probabilities finite in (0,1)",all(is.finite(mat))&&all(mat>0&mat<1))
    mat
  }
  pM <- get_pred(mm$pred,c("pred_M12_L24_apparent","pred_M24_L24_apparent"))
  pE <- get_pred(ee$pred,c("pred_M12_L24","pred_M24_L24"))
  p_metrics <- function(y,p) {
    ans <- t(vapply(seq_len(ncol(p)),function(j)calc_metrics(y,p[,j]),numeric(length(metric_names))))
    dimnames(ans) <- list(colnames(p),metric_names)
    ans
  }
  appR2 <- p_metrics(yM,pM); extR2 <- p_metrics(yE,pE)
  check("R2 apparent MIMIC metrics independently verified",same_num(appR2,r2$apparent_metric_matrix[primary_models,metric_names,drop=FALSE]))
  check("R2 eICU point metrics independently verified",same_num(extR2,r2$external_point_metric_matrix[primary_models,metric_names,drop=FALSE]))
  iR2 <- r2$metric_optimism_array[,primary_models,metric_names,drop=FALSE]
  eR2 <- r2$external_metric_array[,primary_models,metric_names,drop=FALSE]
  check("R2 bootstrap dimensions and finite metrics",identical(dim(iR2),c(200L,2L,9L))&&
        identical(dim(eR2),c(500L,2L,9L))&&all(is.finite(iR2))&&all(is.finite(eR2)))
  correctedR2 <- r2$corrected_metric_matrix[primary_models,metric_names,drop=FALSE]
  check("R2 optimism correction independently verified",same_num(appR2-apply(iR2,c(2,3),mean),correctedR2))

  msg("Step 2/7: conventional score definitions and component QC")
  cohorts <- c(MIMIC="MIMIC-IV",EICU="eICU-CRD")
  role <- c(M12_L24="Original earlier-information model",M24_L24="Original later-information model",
            SAPS_II="Primary conventional benchmark",OASIS="Additional benchmark",SOFA="Supplementary benchmark")
  max_scores <- c(SAPS_II=163,OASIS=75,SOFA=24)
  expected_complete <- list(MIMIC=c(SAPS_II=329,OASIS=951,SOFA=472),EICU=c(SAPS_II=446,OASIS=1148,SOFA=944))
  expected_summary <- list(MIMIC=list(SAPS_II=c(11,34,41,51,112),OASIS=c(13,29,35,41,67),SOFA=c(0,4,6,9,21)),
                           EICU=list(SAPS_II=c(6,28,37,46,103),OASIS=c(8,24,30,38,68),SOFA=c(0,3,5,7,19)))
  source_rows <- list(MIMIC=c(SAPS_II="b__sapsii_row_present",OASIS="b__oasis_row_present",SOFA="b__sofa_row_present"),
                      EICU=c(SAPS_II="b__sapsii_source_row_found",OASIS="b__oasis_source_row_found",SOFA="b__sofa_source_row_found"))
  score_summary <- component_summary <- component_patterns <- list()
  complete_flags <- list()
  for(db in names(cohorts)) {
    z <- if(db=="MIMIC") mm else ee
    s <- if(db=="MIMIC") sM else sE
    complete_flags[[db]] <- list()
    for(sc in score_names) {
      v <- s[,sc]; n <- length(v); cn <- comp[[db]][[sc]]
      require_cols(z$data,source_rows[[db]][[sc]],paste(db,sc,"source flag"))
      check(paste(db,sc,"all source score rows present"),all(nnum(z$data[[source_rows[[db]][[sc]]]])==1))
      check(paste(db,sc,"complete finite integer total within theoretical range"),
            all(is.finite(v))&&all(v==floor(v)&v>=0&v<=max_scores[[sc]]))
      ss <- as.numeric(quantile(v,probs=c(0,.25,.5,.75,1),names=FALSE,type=7))
      check(paste(db,sc,"locked score distribution"),same_num(ss,expected_summary[[db]][[sc]]),paste(ss,collapse=" / "))
      parts <- do.call(cbind,lapply(cn,function(f)nnum(z$data[[f]])))
      colnames(parts) <- cn
      check(paste(db,sc,"component point values valid"),all(is.na(parts)|(is.finite(parts)&parts>=0&parts==floor(parts))))
      nn <- rowSums(!is.na(parts)); complete <- nn==length(cn)
      complete_flags[[db]][[sc]] <- complete
      check(paste(db,sc,"sum of available component points equals recorded total"),same_num(rowSums(parts,na.rm=TRUE),v))
      check(paste(db,sc,"locked complete-component count"),sum(complete)==expected_complete[[db]][[sc]],as.character(sum(complete)))
      score_summary[[length(score_summary)+1L]] <- data.frame(dataset=cohorts[[db]],score=sc,role=role[[sc]],
        source_field=fields[[db]][[sc]],n=n,events=sum(z$y),score_available_n=n,score_missing_n=0L,
        min=ss[1],q1=ss[2],median=ss[3],q3=ss[4],max=ss[5],n_components=length(cn),
        all_component_points_present_n=sum(complete),all_component_points_present_pct=100*mean(complete),
        any_missing_component_points_n=sum(!complete),note="Nonmissing exported component points do not certify raw measurement completeness")
      for(j in seq_along(cn)) component_summary[[length(component_summary)+1L]] <- data.frame(
        dataset=cohorts[[db]],score=sc,component_field=cn[j],cohort_n=n,
        point_present_n=sum(!is.na(parts[,j])),point_missing_n=sum(is.na(parts[,j])),point_missing_pct=100*mean(is.na(parts[,j])),
        zero_point_n=sum(parts[,j]==0,na.rm=TRUE))
      for(k in 0:length(cn)) component_patterns[[length(component_patterns)+1L]] <- data.frame(
        dataset=cohorts[[db]],score=sc,possible_components=length(cn),recorded_component_points=k,
        patients_n=sum(nn==k),events_n=sum(z$y[nn==k]),patients_pct=100*mean(nn==k))
      if(db=="EICU"&&sc%in%c("SAPS_II","SOFA")) {
        f <- if(sc=="SAPS_II") "b__sapsii_observed_component_n" else "b__sofa_observed_component_n"
        require_cols(z$data,f,paste(db,sc,"exported component count"))
        check(paste(db,sc,"component count matches B-v2 audit"),same_num(nn,nnum(z$data[[f]])))
      }
    }
  }
  score_summary <- do.call(rbind,score_summary)
  component_summary <- do.call(rbind,component_summary)
  component_patterns <- do.call(rbind,component_patterns)
  # eICU B-v2 is standard-point rescoring of locally stored first-day inputs.
  # Neither the old total nor the audit-only source probability is a predictor.
  require_cols(ee$data,c("b__sapsii_local_total","b__sofa_local_total","b__oasis_component_sum_qc",
    "b__sapsii_delta_recalc_minus_local","b__sofa_delta_recalc_minus_local","b__reconstruction_type",
    "b__time_window_provenance_flag"),"eICU B-v2 provenance")
  dS <- sE[,"SAPS_II"]-nnum(ee$data$b__sapsii_local_total)
  dF <- sE[,"SOFA"]-nnum(ee$data$b__sofa_local_total)
  check("eICU B-v2 SAPS II corrected total audit",same_num(dS,nnum(ee$data$b__sapsii_delta_recalc_minus_local))&&
    sum(dS!=0)==55L&&all(dS%in%c(0,3)))
  check("eICU B-v2 full SOFA corrected total audit",same_num(dF,nnum(ee$data$b__sofa_delta_recalc_minus_local))&&
    sum(dF!=0)==217L&&all(dF%in%c(-2,0,1,2)))
  check("eICU OASIS component sum audit",same_num(sE[,"OASIS"],nnum(ee$data$b__oasis_component_sum_qc)))
  check("eICU B-v2 provenance explicitly retained",all(as.character(ee$data$b__reconstruction_type)==
    "standard_point_rules_applied_to_local_firstday_physiology")&&all(as.character(ee$data$b__time_window_provenance_flag)==
    "raw_0_24h_audit_is_separate;local_score_input_timestamps_not_verified"))
  require_cols(mm$data,c("b__sapsii_window_match","b__sapsii_id_match","b__sofa_id_match","b__oasis_id_match"),"MIMIC B provenance")
  check("MIMIC score join and SAPS II nominal window audit",all(vapply(c("b__sapsii_window_match","b__sapsii_id_match",
    "b__sofa_id_match","b__oasis_id_match"),function(f)all(nnum(mm$data[[f]])==1),logical(1))))
  rescore_qc <- rbind(
    data.frame(dataset="eICU-CRD",score="SAPS_II",revised_minus_local=as.numeric(names(table(dS))),n=as.integer(table(dS))),
    data.frame(dataset="eICU-CRD",score="SOFA",revised_minus_local=as.numeric(names(table(dF))),n=as.integer(table(dF))),
    data.frame(dataset="eICU-CRD",score="OASIS",revised_minus_local=0,n=length(yE)))
  source_notes <- data.frame(dataset=rep(unname(cohorts),each=3),score=rep(score_names,2),
    source=c("mimiciv_derived.sapsii","mimiciv_derived.oasis","mimiciv_derived.first_day_sofa",
             "EICU-B-v2: standard SAPS II points applied to stored first-day inputs",
             "EICU-B-v2: local pivoted_oasis total, component sum checked",
             "EICU-B-v2: full six-component SOFA standard point rules applied to stored first-day inputs"),
    timing=c(rep("Nominal first-day derived score; upstream inputs can include pre-ICU data; complete timestamps not verified",3),
             rep("Nominal first-day derived inputs; raw 0-24 h audit separate; upstream local input timestamps not verified",3)),
    interpretation=rep("Retrospective reference benchmark at common L24; not a verified prospectively available 12-h or strict real-time 24-h score",6))

  msg("Step 3/7: raw discrimination and MIMIC-only score-to-risk mappings")
  coefmat <- t(vapply(score_names,function(sc)fit_score(yM,sM[,sc]),numeric(2)))
  dimnames(coefmat) <- list(score_names,c("intercept","coefficient_per_point"))
  predict_scores <- function(s,co) {
    ans <- vapply(score_names,function(sc)score_prob(co[sc,],s[,sc]),numeric(nrow(s)))
    colnames(ans) <- score_names
    ans
  }
  psM <- predict_scores(sM,coefmat); psE <- predict_scores(sE,coefmat)
  appS <- p_metrics(yM,psM); extS <- p_metrics(yE,psE)
  rawM <- t(vapply(score_names,function(sc)raw_discrimination(yM,sM[,sc]),numeric(2)))
  rawE <- t(vapply(score_names,function(sc)raw_discrimination(yE,sE[,sc]),numeric(2)))
  dimnames(rawM) <- dimnames(rawE) <- list(score_names,c("AUC","AUPRC"))
  # Independent rank-sum AUC audit of B exports joined to R2 outcomes.
  # These are QC targets only; no benchmark result is overwritten.
  check("Raw score AUC independently cross-checked against B exports",
    same_num(rawM[,"AUC"],c(.8039813309689178,.7774062854046598,.7567576720358603),tol=1e-8)&&
    same_num(rawE[,"AUC"],c(.7398482820169567,.7161291435198658,.6638524037103863),tol=1e-8))
  check("MIMIC mapping positive slopes and preserves raw ranking",all(coefmat[,2]>0)&&same_num(rawM,appS[,c("AUC","AUPRC")],tol=1e-8))
  check("eICU frozen mapping preserves raw ranking",same_num(rawE,extS[,c("AUC","AUPRC")],tol=1e-8))
  mapping <- data.frame(score=score_names,role=role[score_names],intercept=coefmat[,1],coefficient_per_point=coefmat[,2],
    OR_per_point=exp(coefmat[,2]),development_n=length(yM),development_events=sum(yM),
    formula="p = plogis(intercept + coefficient_per_point * total_score); clip to [1e-6, 1-1e-6]",
    external_mapping="Frozen MIMIC coefficients; no eICU fitting or recalibration",row.names=NULL)

  msg("Step 4/7: 200 patient bootstrap draws; refit only score-to-risk models")
  ni <- 200L; ne <- 500L
  iS <- array(NA_real_,dim=c(ni,3L,9L),dimnames=list(NULL,score_names,metric_names))
  i_train <- i_test <- iS
  i_co <- array(NA_real_,dim=c(ni,3L,2L),dimnames=list(NULL,score_names,colnames(coefmat)))
  draw_audit <- vector("list",ni+ne)
  internal_r2_train_prev <- iR2[,"M12_L24","Observed_event_rate"]+mean(yM)
  internal_r2_test_prev <- iR2[,"M24_L24","Observed_event_rate"]+mean(yM)
  for(i in seq_len(ni)) {
    set.seed(seed+100000L+i)
    idx <- sample(seq_len(length(yM)),size=length(yM),replace=TRUE)
    y <- yM[idx]; s <- sM[idx,,drop=FALSE]
    if(length(unique(y))!=2L) stop("MIMIC single outcome class at iteration ",i)
    # Event rate is independent of the model/MI. Checks paired replay for ALL draws.
    if(max(abs(mean(y)-c(internal_r2_train_prev[i],internal_r2_test_prev[i])))>1e-12)
      stop("R2 internal bootstrap replay mismatch at iteration ",i,"; run with the same R/RNG environment")
    co <- t(vapply(score_names,function(sc)fit_score(y,s[,sc]),numeric(2)))
    dimnames(co) <- dimnames(coefmat)
    i_co[i,,] <- co
    tr <- p_metrics(y,predict_scores(s,co)); te <- p_metrics(yM,predict_scores(sM,co))
    i_train[i,,] <- tr; i_test[i,,] <- te; iS[i,,] <- tr-te
    draw_audit[[i]] <- data.frame(cohort="MIMIC-IV",iteration=i,n=length(idx),events=sum(y),event_rate=mean(y),
      R2_event_rate=internal_r2_train_prev[i],abs_event_rate_difference=abs(mean(y)-internal_r2_train_prev[i]),
      distinct_sample_units=length(unique(idx)),sampled_units=length(idx),unit="patient")
    if(i%%50L==0L) msg("Internal ",i," / ",ni)
  }
  check("All 200 score internal bootstrap metric vectors finite",all(is.finite(iS))&&all(is.finite(i_train))&&all(is.finite(i_test)))
  correctedS <- appS-apply(iS,c(2,3),mean)
  check("All corrected internal metrics finite",all(is.finite(correctedS)))
  internal_point <- rbind(correctedR2,correctedS)[model_names,metric_names,drop=FALSE]
  apparent_point <- rbind(appR2,appS)[model_names,metric_names,drop=FALSE]
  internal_optimism <- array(NA_real_,dim=c(ni,5L,9L),dimnames=list(NULL,model_names,metric_names))
  internal_optimism[,primary_models,] <- iR2
  internal_optimism[,score_names,] <- iS
  check("Internal combined optimism accounting",same_num(apparent_point-apply(internal_optimism,c(2,3),mean),internal_point))

  msg("Step 5/7: 500 external hospital-cluster draws; reuse R2 repeated-MICE model metrics")
  clusters <- as.character(nnum(ee$pred$hospitalid))
  unique_clusters <- unique(clusters) # DO NOT sort: exact R2 original cluster order.
  check("172 external hospitals in original order",length(unique_clusters)==172L&&!anyNA(clusters))
  eS <- array(NA_real_,dim=c(ne,3L,9L),dimnames=list(NULL,score_names,metric_names))
  raw_boot <- array(NA_real_,dim=c(ne,3L,2L),dimnames=list(NULL,score_names,c("AUC","AUPRC")))
  for(i in seq_len(ne)) {
    set.seed(seed+400000L+i)
    sampled_clusters <- sample(unique_clusters,length(unique_clusters),replace=TRUE)
    idx <- unlist(lapply(sampled_clusters,function(cl)which(clusters==cl)),use.names=FALSE)
    y <- yE[idx]
    if(length(unique(y))!=2L) stop("eICU single outcome class at iteration ",i)
    rr <- eR2[i,primary_models,"Observed_event_rate"]
    if(max(abs(mean(y)-rr))>1e-12) stop("R2 external bootstrap replay mismatch at iteration ",i,
      "; run with the same R/RNG environment; cannot form paired differences")
    eS[i,,] <- p_metrics(y,psE[idx,,drop=FALSE])
    raw_boot[i,,] <- t(vapply(score_names,function(sc)raw_discrimination(y,sE[idx,sc]),numeric(2)))
    draw_audit[[ni+i]] <- data.frame(cohort="eICU-CRD",iteration=i,n=length(idx),events=sum(y),event_rate=mean(y),
      R2_event_rate=unname(rr[1]),abs_event_rate_difference=abs(mean(y)-unname(rr[1])),
      distinct_sample_units=length(unique(sampled_clusters)),sampled_units=length(sampled_clusters),unit="hospital")
    if(i%%100L==0L) msg("External ",i," / ",ne)
  }
  draw_audit <- do.call(rbind,draw_audit)
  check("All 700 R2 bootstrap event-rate replay checks",nrow(draw_audit)==700L&&max(draw_audit$abs_event_rate_difference)<1e-12)
  check("All 500 score external bootstrap metrics finite",all(is.finite(eS))&&all(is.finite(raw_boot)))
  check("All 500 raw-score discrimination draws match mapped-score draws",same_num(raw_boot,eS[,,c("AUC","AUPRC"),drop=FALSE],tol=1e-8))
  external_point <- rbind(extR2,extS)[model_names,metric_names,drop=FALSE]
  external_draws <- array(NA_real_,dim=c(ne,5L,9L),dimnames=list(NULL,model_names,metric_names))
  external_draws[,primary_models,] <- eR2
  external_draws[,score_names,] <- eS
  check("All combined external draws finite",all(is.finite(external_draws)))

  msg("Step 6/7: prepare aggregate comparison tables")
  # Raw discrimination is not fit to outcome; do not claim this is an
  # optimism-corrected score-to-risk analysis. MIMIC raw scores are descriptive.
  raw_rows <- list(); perf_rows <- list(); opt_rows <- list(); diff_rows <- list()
  for(sc in score_names) for(mt in c("AUC","AUPRC")) {
    raw_rows[[length(raw_rows)+1L]] <- data.frame(dataset="MIMIC-IV",score=sc,role=role[[sc]],metric=mt,
      n=length(yM),events=sum(yM),estimate=rawM[sc,mt],lower_95CI=NA_real_,upper_95CI=NA_real_,
      method="Raw first-day score; no fitted probability mapping; full-cohort discrimination")
    raw_rows[[length(raw_rows)+1L]] <- data.frame(dataset="eICU-CRD",score=sc,role=role[[sc]],metric=mt,
      n=length(yE),events=sum(yE),estimate=rawE[sc,mt],lower_95CI=quant(raw_boot[,sc,mt],.025),upper_95CI=quant(raw_boot[,sc,mt],.975),
      method="Raw first-day score; 500 paired hospital-cluster bootstrap draws")
  }
  for(m in model_names) for(mt in metric_names) {
    perf_rows[[length(perf_rows)+1L]] <- data.frame(dataset="MIMIC-IV",model=m,role=role[[m]],metric=mt,
      n=length(yM),events=sum(yM),estimate=internal_point[m,mt],lower_95CI=NA_real_,upper_95CI=NA_real_,
      validation="Bootstrap optimism-corrected; point estimates only",bootstrap_n=ni)
    perf_rows[[length(perf_rows)+1L]] <- data.frame(dataset="eICU-CRD",model=m,role=role[[m]],metric=mt,
      n=length(yE),events=sum(yE),estimate=external_point[m,mt],lower_95CI=quant(external_draws[,m,mt],.025),
      upper_95CI=quant(external_draws[,m,mt],.975),validation="External validation without refitting or recalibration; hospital-cluster CI",bootstrap_n=ne)
    opt_rows[[length(opt_rows)+1L]] <- data.frame(model=m,metric=mt,apparent=apparent_point[m,mt],
      mean_optimism=mean(internal_optimism[,m,mt]),corrected=internal_point[m,mt],bootstrap_n=ni)
  }
  raw_table <- do.call(rbind,raw_rows)
  perf <- do.call(rbind,perf_rows)
  optimism <- do.call(rbind,opt_rows)
  # Compare both original models to all conventional score references.
  # Brier difference reversed so positive always favors the original model.
  diff_label <- c(AUC="Delta_AUC",AUPRC="Delta_AUPRC",Brier="Brier_reduction",Scaled_Brier="Delta_Scaled_Brier")
  for(m in primary_models) for(sc in score_names) for(mt in primary_metric_names) {
    sign <- if(mt=="Brier") -1 else 1
    int_delta <- sign*(internal_point[m,mt]-internal_point[sc,mt])
    app_delta <- sign*(apparent_point[m,mt]-apparent_point[sc,mt])
    opt_delta <- sign*(internal_optimism[,m,mt]-internal_optimism[,sc,mt])
    stopifnot(abs(int_delta-(app_delta-mean(opt_delta)))<1e-10)
    ext_delta <- sign*(external_point[m,mt]-external_point[sc,mt])
    boot_delta <- sign*(external_draws[,m,mt]-external_draws[,sc,mt])
    diff_rows[[length(diff_rows)+1L]] <- data.frame(dataset="MIMIC-IV",model=m,comparator=sc,comparator_role=role[[sc]],
      metric=diff_label[[mt]],estimate=int_delta,lower_95CI=NA_real_,upper_95CI=NA_real_,n=length(yM),events=sum(yM),
      bootstrap_n=ni,direction="Positive favors original model",validation="Paired optimism-corrected point difference")
    diff_rows[[length(diff_rows)+1L]] <- data.frame(dataset="eICU-CRD",model=m,comparator=sc,comparator_role=role[[sc]],
      metric=diff_label[[mt]],estimate=ext_delta,lower_95CI=quant(boot_delta,.025),upper_95CI=quant(boot_delta,.975),
      n=length(yE),events=sum(yE),bootstrap_n=ne,direction="Positive favors original model",
      validation="Paired hospital-cluster percentile CI; R2 MICE repeated; conventional score risks fixed")
  }
  differences <- do.call(rbind,diff_rows)
  fmt <- function(x,l,u,digits=3L) {
    a <- sprintf(paste0("%.",digits,"f"),x)
    if(is.finite(l)&&is.finite(u)) paste0(a," (",sprintf(paste0("%.",digits,"f"),l)," to ",sprintf(paste0("%.",digits,"f"),u),")") else a
  }
  make_wide <- function(dat,metrics) {
    out <- list()
    for(db in unname(cohorts)) for(m in model_names) {
      z <- dat[dat$dataset==db & dat$model==m,,drop=FALSE]
      ans <- data.frame(dataset=db,model=m,role=role[[m]],n=z$n[1],events=z$events[1],stringsAsFactors=FALSE)
      for(mt in metrics) {
        zz <- z[z$metric==mt,,drop=FALSE]
        stopifnot(nrow(zz)==1L)
        ans[[mt]] <- fmt(zz$estimate,zz$lower_95CI,zz$upper_95CI)
      }
      out[[length(out)+1L]] <- ans
    }
    do.call(rbind,out)
  }
  performance_table <- make_wide(perf,primary_metric_names)
  calibration_table <- make_wide(perf,c("O_E_ratio","Calibration_intercept","Calibration_slope","Mean_predicted_risk"))
  # Original model rows copied from the locked result through verified bundle;
  # independently verify all original estimates and external quantile bounds.
  orig <- r2$primary_performance
  zz <- perf[perf$model%in%primary_models,,drop=FALSE]
  key <- function(a) paste(a$dataset,a$model,a$metric,sep="|")
  ix <- match(key(zz),key(orig))
  check("All 36 R2 model metrics preserved",nrow(zz)==36L&&!anyNA(ix)&&same_num(zz$estimate,orig$estimate[ix]))
  ext <- zz$dataset=="eICU-CRD"
  check("All 18 R2 external interval bounds preserved",same_num(zz$lower_95CI[ext],orig$lower_95CI[ix[ext]])&&
    same_num(zz$upper_95CI[ext],orig$upper_95CI[ix[ext]]))
  check("Benchmark output row counts",nrow(perf)==90L&&nrow(differences)==48L&&nrow(raw_table)==12L&&nrow(mapping)==3L)
  boot_summary <- data.frame(analysis=c("MIMIC patient optimism correction","eICU hospital-cluster validation"),
    requested=c(ni,ne),successful=c(ni,ne),failed=c(0L,0L),R2_event_rate_match=c(ni,ne),
    note=c("Refit score-to-risk logistic model in each patient bootstrap; reuse R2 full-MI ridge optimism on identical draws",
      "MIMIC score-to-risk mapping frozen; R2 model metrics from original repeated-MICE hospital bootstrap on identical draws"))
  notes <- data.frame(topic=c("Study endpoint","Cohorts","Comparison scope","Primary benchmark","Other benchmarks","Score sources",
    "Component availability","Raw discrimination","Probability mapping","Internal validation","External validation",
    "Paired comparison","Uncertainty","Clinical interpretation","R2 review status","Privacy"),
    detail=c("28-day post-landmark in-hospital mortality from original R0/R2 endpoint only; no B all-hospital-death flag used",
    "Common 24-hour landmark; same 1,009/201 and 2,112/249 patients/events for all five models",
    "Nominal first-day retrospective scores; not compared as scores available at 12 h. Upstream exact timestamps not verified, particularly local eICU inputs.",
    "SAPS II selected as primary conventional comparator before inspecting R3 results; standard point rules applied to local eICU first-day physiology",
    "OASIS additional; full six-component SOFA supplementary; no nonrenal SOFA or older uncorrected local SAPS II/SOFA",
    "MIMIC stored score totals; eICU B-v2 corrected totals and unchanged OASIS; never substitute old score probabilities",
    "All totals present; missing component points can contribute zero under score derivation conventions. Component presence not raw measurement completeness.",
    "AUC fixed direction higher score=higher risk; AUPRC same PRROC integration as R2; no score-specific published probability used",
    "Fit y~total_score separately for each score in MIMIC only (logistic regression, intercept and linear total); apply same coefficients to eICU",
    "200 patient resamples; score mapping refit each time; optimism corrected point estimates, no CIs for corrected internal performance",
    "500 hospital-cluster resamples; frozen score probabilities; original R2 outcome-excluded MICE repeated for original ridge models; no eICU coefficient updates",
    "Replay original R2 seed, order, cluster sampling, and bootstrap iteration; compare on same draws. Positive differences favor original model; Brier comparator minus model.",
    "External percentile CIs (quantile type 6, as in R2) conditional on fitted development models; original ridge missing-data processing repeated within each external draw. No multiplicity-adjusted inference.",
    "Benchmarks contextualize performance, do not demonstrate clinical utility or superiority to a prospectively deployed score; no score selection by observed performance",
    if(file.exists(r2_review)) "Accepted audited R2 historical Brier upper CI rounding difference (0.099 vs 0.100); use current R2 result" else "R2 PASS",
    "R3_RESULTS.xlsx/Tables contain aggregate results only. Private/R3_score_bundle.rds includes patient-level aligned data; keep local."))
  runtime <- data.frame(component=c("R","platform","RNG","R2_version","R2_bundle_MD5","R0_MIMIC_MD5","R0_EICU_MD5","seed_main","pROC","PRROC","openxlsx"),
    value=c(R.version.string,R.version$platform,paste(RNGkind(),collapse=" / "),cfg$version,as.character(tools::md5sum(bundle_path)),
      as.character(tools::md5sum(paths)),as.character(seed),vapply(c("pROC","PRROC","openxlsx"),function(p)as.character(utils::packageVersion(p)),character(1))))

  check("R0/R2 input hashes unchanged",identical(as.character(tools::md5sum(input_paths)),input_md5))
  msg("Step 7/7: save aggregate results and reproducibility bundle")
  # No patient IDs or row-level predictions are exported to aggregate tables.
  sheets <- list(README=notes,QC_CHECKS=qc,BOOTSTRAP_QC=boot_summary,SCORE_SUMMARY=score_summary,
    COMPONENT_MISSING=component_summary,COMPONENT_PATTERNS=component_patterns,SCORE_SOURCES=source_notes,
    EICU_RESCORE_QC=rescore_qc,SCORE_RISK_MODELS=mapping,RAW_DISCRIMINATION=raw_table,
    PERFORMANCE_TABLE=performance_table,CALIBRATION_TABLE=calibration_table,PERFORMANCE_FULL=perf,
    PAIRED_COMPARISONS=differences,INTERNAL_OPTIMISM=optimism,BOOTSTRAP_REPLAY=draw_audit,RUNTIME=runtime)
  for(nm in names(sheets)) write.csv(sheets[[nm]],file.path(tables_dir,paste0(nm,".csv")),row.names=FALSE,na="")
  # Keep only required row-level values and aggregate draws in private bundle.
  bundle <- list(version=version,configuration=cfg,score_fields=fields,component_fields=comp,coefficients=coefmat,
    mimic=list(ids=mm$pred[,c("subject_id","hadm_id","stay_id"),drop=FALSE],y=yM,scores=sM,primary_prob=pM,score_prob=psM,complete_components=complete_flags$MIMIC),
    eicu=list(ids=ee$pred[,c("uniquepid","patienthealthsystemstayid","patientunitstayid","hospitalid"),drop=FALSE],y=yE,scores=sE,primary_prob=pE,score_prob=psE,complete_components=complete_flags$EICU),
    internal_score_bootstrap_coefficients=i_co,internal_score_train_metrics=i_train,internal_score_test_metrics=i_test,
    internal_optimism=internal_optimism,internal_apparent=apparent_point,internal_corrected=internal_point,
    external_draws=external_draws,external_point=external_point,raw_external_discrimination_draws=raw_boot,
    score_summary=score_summary,performance=perf,paired_comparisons=differences,draw_audit=draw_audit)
  saveRDS(bundle,file.path(private_dir,"R3_score_bundle.rds"))
  wb <- openxlsx::createWorkbook(creator="COPD L24 revision")
  header <- openxlsx::createStyle(fontColour="#FFFFFF",fgFill="#203B55",textDecoration="bold",valign="center",wrapText=TRUE)
  body_num <- openxlsx::createStyle(numFmt="0.000000")
  for(nm in names(sheets)) {
    tab <- sheets[[nm]]
    openxlsx::addWorksheet(wb,nm,gridLines=FALSE)
    openxlsx::writeData(wb,nm,tab,headerStyle=header,withFilter=TRUE,keepNA=FALSE)
    openxlsx::freezePane(wb,nm,firstRow=TRUE)
    openxlsx::setRowHeights(wb,nm,rows=1,heights=30)
    widths <- vapply(seq_along(tab),function(j) {
      x <- as.character(tab[[j]]); x <- x[!is.na(x)]
      min(75,max(14,nchar(names(tab)[j])+2,if(length(x))as.numeric(quantile(nchar(x),.95,names=FALSE))+2 else 0))
    },numeric(1))
    openxlsx::setColWidths(wb,nm,cols=seq_along(tab),widths=widths)
    if(nm%in%c("README","SCORE_SOURCES")) {
      openxlsx::addStyle(wb,nm,style=openxlsx::createStyle(wrapText=TRUE,valign="top"),rows=2:(nrow(tab)+1),cols=seq_along(tab),gridExpand=TRUE,stack=TRUE)
      openxlsx::setRowHeights(wb,nm,rows=2:(nrow(tab)+1),heights=56)
    }
    decimal_cols <- which(vapply(tab,function(x)is.numeric(x)&&any(is.finite(x)&abs(x-round(x))>1e-10),logical(1)))
    if(length(decimal_cols))openxlsx::addStyle(wb,nm,style=body_num,rows=2:(nrow(tab)+1),cols=decimal_cols,gridExpand=TRUE,stack=TRUE)
  }
  # Write temporary workbook and validate before replacing old aggregate workbook.
  dest <- file.path(out_dir,"R3_RESULTS.xlsx")
  tmp <- file.path(out_dir,"R3_RESULTS_tmp.xlsx")
  openxlsx::saveWorkbook(wb,tmp,overwrite=TRUE)
  stopifnot(identical(openxlsx::getSheetNames(tmp),names(sheets)))
  for(nm in c("QC_CHECKS","PERFORMANCE_FULL","PAIRED_COMPARISONS")) {
    re <- openxlsx::read.xlsx(tmp,sheet=nm)
    stopifnot(nrow(re)==nrow(sheets[[nm]]))
  }
  if(!file.copy(tmp,dest,overwrite=TRUE)) stop("Cannot write R3_RESULTS.xlsx; close Excel and retry")
  unlink(tmp)
  writeLines(capture.output(sessionInfo()),file.path(out_dir,"R3_sessionInfo.txt"))
  if(!identical(as.character(tools::md5sum(input_paths)),input_md5))
    stop("R0/R2 input files changed during R3; results are not valid")
  elapsed <- as.numeric(difftime(Sys.time(),start_time,units="mins"))
  writeLines(c("R3 COMPUTATION COMPLETE",paste("Version:",version),paste("Completed:",Sys.time()),
    sprintf("Elapsed minutes: %.2f",elapsed),"Inspect R3_RESULTS.xlsx. Private bundle contains patient-level data."),file.path(out_dir,"R3_COMPLETE.txt"))
  writeLines(c("R3 PASS",paste("Version:",version),paste("QC checks:",nrow(qc)),"All 200/500 paired draw replay checks passed.",
    "All locked original model metrics preserved.","No primary model refitting or reimputation in R3.",
    "Review R3_RESULTS.xlsx locally; disclose only approved aggregate results."),file.path(out_dir,"R3_PASS.txt"))
  partial <- file.path(out_dir,"R3_QC_partial.csv"); if(file.exists(partial)) unlink(partial)
  msg("R3 PASS; elapsed minutes: ",sprintf("%.2f",elapsed))
  print(performance_table,row.names=FALSE)
  cat("\nResults: ",dest,"\n",sep="")
  invisible(NULL)
}
tryCatch(r3_main(),error=function(e) {
  for(nm in c("R3_PASS.txt","R3_COMPLETE.txt")) { f<-file.path(out_dir,nm); if(file.exists(f)) unlink(f) }
  writeLines(c("R3 FAILED",format(Sys.time()),conditionMessage(e),
    "Do not use incomplete or stale results; preserve R0/R2 inputs."),file.path(out_dir,"R3_FAILED.txt"))
  stop("R3 failed: ",conditionMessage(e),"\nSee R3_FAILED.txt in ",out_dir,call.=FALSE)
})
