# ============================================================================
# R5_Clinical_Trajectory.R
# COPD and documented hypercapnic acidosis: common 24-h landmark analysis
# Public reproducibility script | R5 public release v1
#
# Supplementary Table S11: exploratory trajectory model versus the original
# 24-h model. Requires formal R0 and R2 outputs from the same data and R
# environment. R2 supplies the verified, data-free R2_engine.R in its results.
# Historical Excel and SQL-export input modes are handled by R00/R0.
# Run the entire script from the project root, or set COPD_PROJECT_ROOT.
#
# Keep the original ten 24-h predictors; add paired pH and PaCO2 changes,
# the new paired blood gas flag, and two IMV cutoff-state transition flags.
# Carry-forward means zero recorded change, not verified physiologic stability.
# IMV transitions are differences between documented cutoff states, not
# verified initiation, extubation, or treatment effects.
# The two primary R2 fits, predictions, performance and resampling stay frozen.
# New trajectory fit: outcome-excluded model-specific MI (m=20, maxit=10,
# PMM donors=5), ridge logistic regression, 10-fold CV, lambda.min;
# 200 patient-level internal and 500 hospital-cluster external bootstrap draws.
# R2's 24-h seeds and folds are replayed; imputations may differ by feature set.
#
# COPD_R5_MODE=smoke reduces new-fit MI and bootstrap only (formal R2 required).
# Smoke output is kept separate and must not be used for publication.
# COPD_R5_WORKERS=1 or 2 (default 2). COPD_R5_RESTART_CHECKPOINTS=1 deliberately
# discards R5 checkpoints in the selected output directory; default 0 resumes
# only with a matching signature. Do not reuse pre-public-release checkpoints.
# Match the R2 environment; no packages are installed or upgraded by R5.
# Keep results_private, patient-level outputs, RDS objects and checkpoints local.
# Review disclosure permissions before sharing aggregate or parameter outputs.
# Public changes: paths, package checks, checkpoint release provenance, formal
# status and input-integrity checks. No statistical algorithm changes.
# ============================================================================

PROJECT_ROOT <- normalizePath(Sys.getenv("COPD_PROJECT_ROOT", unset="."),
                              winslash="/", mustWork=TRUE)
data_dir <- Sys.getenv("COPD_RESULTS_DIR", unset=file.path(PROJECT_ROOT,"results_private"))
r0_dir <- Sys.getenv("COPD_REVISION_R0_DIR", unset=file.path(data_dir,"R0_Data_QC"))
# Inherit the R2 output override unless explicitly selecting a reviewed archive.
r2_default <- Sys.getenv("COPD_REVISION_R2_DIR", unset="")
if(!nzchar(r2_default)) r2_default <- file.path(data_dir,"R2_Primary_Model")
r2_dir <- Sys.getenv("COPD_R5_R2_INPUT_DIR", unset=r2_default)
run_mode <- Sys.getenv("COPD_R5_MODE", unset="final") # final | smoke
restart_flag <- Sys.getenv("COPD_R5_RESTART_CHECKPOINTS", unset="0")
if(!restart_flag %in% c("0","1")) stop("COPD_R5_RESTART_CHECKPOINTS must be 0 or 1")
restart_checkpoints <- identical(restart_flag,"1")
if(!run_mode %in% c("final","smoke")) stop("COPD_R5_MODE must be final or smoke")
out_dir <- Sys.getenv("COPD_R5_OUTPUT_DIR", unset=file.path(data_dir,"R5_Clinical_Trajectory"))
if(run_mode=="smoke") out_dir <- paste0(out_dir,"_SMOKE_NOT_FOR_PUBLICATION")
# Never allow the output folder to be an input folder or its ancestor.
canon <- function(x) tolower(normalizePath(x,winslash="/",mustWork=FALSE))
if(any(vapply(c(r0_dir,r2_dir),function(x) {
  a <- canon(out_dir); b <- canon(x)
  identical(a,b)||startsWith(a,paste0(b,"/"))||startsWith(b,paste0(a,"/"))
},logical(1)))) stop("R5 output must be separate from R0/R2 input directories")
dir.create(out_dir,recursive=TRUE,showWarnings=FALSE)
if(!dir.exists(out_dir)) stop("Cannot create R5 output directory")
status_files <- c("R5_PASS.txt","R5_REVIEW.txt","R5_FAILED.txt","R5_COMPLETE.txt","R5_SMOKE_COMPLETE.txt")
for(f in status_files) { p <- file.path(out_dir,f); if(file.exists(p)&&unlink(p)!=0L) stop("Cannot clear stale marker: ",p) }

r5_main <- function() {
  version <- "R5_CLINICAL_TRAJECTORY_20261130_v1"
  public_release_revision <- "R5_PUBLIC_v1"
  start_time <- Sys.time()
  old_options <- options(repos=c(CRAN="https://cloud.r-project.org"),stringsAsFactors=FALSE,warn=1,
                         future.globals.maxSize=16*1024^3)
  old_rng <- RNGkind()
  on.exit({if(requireNamespace("future",quietly=TRUE)) future::plan(future::sequential)
    options(old_options);do.call(RNGkind,as.list(old_rng))},add=TRUE)
  packages <- c("dplyr","tidyr","mice","glmnet","pROC","PRROC","future","future.apply","openxlsx")
  missing_packages <- packages[!vapply(packages,requireNamespace,logical(1),quietly=TRUE)]
  if(length(missing_packages)) stop("Missing R packages: ",paste(missing_packages,collapse=", "),
    ". Install the documented versions used for R2; R5 never installs or upgrades packages.")
  msg <- function(...) cat(format(Sys.time(),"%H:%M:%S")," | ",...,"\n",sep="")
  cpdir <- file.path(out_dir,"Checkpoints"); tabdir <- file.path(out_dir,"Tables"); privdir <- file.path(out_dir,"Private")
  if(restart_checkpoints && dir.exists(cpdir)) unlink(cpdir,recursive=TRUE,force=TRUE)
  for(d in c(cpdir,tabdir,privdir)) dir.create(d,recursive=TRUE,showWarnings=FALSE)
  qc <- data.frame(check=character(),status=character(),detail=character())
  check <- function(label,ok,detail="") {
    pass <- isTRUE(ok)
    qc <<- rbind(qc,data.frame(check=label,status=if(pass)"PASS"else"FAIL",detail=as.character(detail)))
    if(!pass) {write.csv(qc,file.path(out_dir,"R5_QC_partial.csv"),row.names=FALSE,na="");stop(label,": ",detail,call.=FALSE)}
    invisible(TRUE)
  }
  req <- function(d,fields,tag) check(paste(tag,"required columns"),all(fields%in%names(d)),paste(setdiff(fields,names(d)),collapse=", "))
  nnum <- function(x) suppressWarnings(as.numeric(if(is.factor(x))as.character(x)else x))
  same_num <- function(x,y,tol=1e-10) {
    x <- as.numeric(x); y <- as.numeric(y)
    length(x)==length(y)&&identical(is.na(x),is.na(y))&&all(is.finite(x[!is.na(x)]))&&
      all(is.finite(y[!is.na(y)]))&&all(abs(x[!is.na(x)]-y[!is.na(y)])<=tol)
  }
  rows <- function(x) if(length(x)) do.call(rbind,x) else data.frame(note="No records")
  msg("Step 1/6: provenance, original model engine, input alignment")
  paths <- c(MIMIC=file.path(r0_dir,"MIMIC_master.rds"),EICU=file.path(r0_dir,"EICU_master.rds"))
  bp <- file.path(r2_dir,"R2_primary_bundle.rds"); ep <- file.path(r2_dir,"R2_engine.R")
  check("R0 PASS",file.exists(file.path(r0_dir,"R0_PASS.txt"))&&
          identical(readLines(file.path(r0_dir,"R0_PASS.txt"),n=1L,warn=FALSE),"R0 PASS"))
  check("R2 formal completion",file.exists(file.path(r2_dir,"R2_COMPLETE.txt"))&&
          grepl("^R2 COMPUTATION COMPLETE",readLines(file.path(r2_dir,"R2_COMPLETE.txt"),n=1L,warn=FALSE)))
  rp <- file.exists(file.path(r2_dir,"R2_PASS.txt")); rr <- file.exists(file.path(r2_dir,"R2_REVIEW.txt"))
  check("R2 status",xor(rp,rr)&&!file.exists(file.path(r2_dir,"R2_FAILED.txt"))&&
    !file.exists(file.path(r2_dir,"R2_SMOKE_COMPLETE.txt"))&&
    (if(rp) {
      identical(readLines(file.path(r2_dir,"R2_PASS.txt"),n=1L,warn=FALSE),"R2 PASS")
    } else if(rr) {
      identical(readLines(file.path(r2_dir,"R2_REVIEW.txt"),n=1L,warn=FALSE),"R2 REVIEW")
    } else FALSE))
  check("R0/R2 inputs exist",all(file.exists(c(paths,bp,ep))))
  r2 <- readRDS(bp); cfg <- r2$configuration
  check("R2 formal version/settings",identical(cfg$version,"R2_PRIMARY_REPRODUCTION_20261130_v1")&&
    identical(cfg$mode,"final")&&cfg$primary_landmark==24L&&identical(cfg$outcome_var,"death_28d_after_landmark")&&
    cfg$mice_m==20L&&cfg$mice_maxit==10L&&cfg$mice_donors==5L&&cfg$nfolds_final==10L&&cfg$nfolds_bootstrap==10L&&
    identical(cfg$lambda_choice,"lambda.min")&&cfg$seed_main==20260724L&&cfg$n_boot_internal==200L&&cfg$n_boot_external==500L&&
    isFALSE(cfg$mice_include_outcome_in_mimic)&&isFALSE(cfg$mice_include_outcome_in_eicu)&&isFALSE(cfg$primary_external_recalibration))
  input_files <- c(paths,bp,ep)
  input_hash <- as.character(tools::md5sum(input_files))
  check("Input MD5 values readable",length(input_hash)==4L&&!anyNA(input_hash)&&all(nchar(input_hash)==32L))
  check("R0 MD5 equals R2 input",identical(input_hash[1:2],as.character(cfg$run_signature$source_md5)))
  # This hash is of the actual R2_engine.R in the uploaded formal R2 archive.
  check("Original R2 engine integrity",identical(input_hash[4],"d3922a3a42557c75113b15395ce89b88"),
    "Use the verified R2_engine.R in the formal R2 output folder, not an edited copy. Public R2 writes the canonical archive bytes.")
  if(rr) {
    bad <- r2$replication[r2$replication$status!="PASS",,drop=FALSE]
    check("Only reviewed R2 rounding discrepancy",nrow(bad)==1L&&identical(as.character(bad$dataset),"eICU-CRD")&&
      identical(as.character(bad$model),"M24_L24")&&identical(as.character(bad$metric),"Brier")&&
      isTRUE(bad$point_rounding_match)&&abs(bad$upper_95CI-0.0994711377777581)<1e-8&&all(r2$replication_delta$status=="PASS"))
  } else check("R2 historical replication",all(r2$replication$status=="PASS")&&all(r2$replication_delta$status=="PASS"))
  check("R2 bootstrap complete",identical(as.integer(r2$internal_success_iterations),seq_len(200L))&&
    identical(as.integer(r2$external_success_iterations),seq_len(500L)))
  check("R2 RNG",identical(as.character(cfg$run_signature$RNG),c("L'Ecuyer-CMRG","Inversion","Rejection")))
  # R2 replay must be performed with the same R/critical package versions.
  pv <- vapply(packages,function(p)as.character(utils::packageVersion(p)),character(1))
  core <- c("dplyr","tidyr","mice","glmnet","pROC","PRROC")
  check("Same R and core package versions as R2",identical(R.version.string,cfg$run_signature$R_version)&&
    all(pv[core]==cfg$run_signature$packages[core]),"Do not update R or analysis packages between R2 and R5")
  RNGkind("L'Ecuyer-CMRG",normal.kind="Inversion",sample.kind="Rejection")
  eng <- new.env(parent=globalenv());sys.source(ep,envir=eng)
  original <- cfg$model_specs; primary <- c("M12_L24","M24_L24"); outcome <- cfg$outcome_var; seed <- cfg$seed_main
  check("Engine locked original specifications",identical(eng$model_specs,original)&&identical(names(original),primary)&&
    identical(eng$outcome_var,outcome)&&eng$mice_m==20L&&eng$mice_maxit==10L&&eng$mice_donors==5L&&
    identical(eng$mice_continuous_method,"pmm")&&identical(eng$mice_binary_method,"logreg")&&identical(eng$lambda_choice,"lambda.min"))
  m <- if(run_mode=="final")20L else 2L; maxit <- if(run_mode=="final")10L else 2L
  ni <- if(run_mode=="final")200L else 3L; ne <- if(run_mode=="final")500L else 3L
  workers <- suppressWarnings(as.integer(Sys.getenv("COPD_R5_WORKERS",unset="2")))
  if(length(workers)!=1L||is.na(workers)||!workers%in%c(1L,2L))stop("COPD_R5_WORKERS must be 1 or 2")
  if(workers==2L) future::plan(future::multisession,workers=2L) else future::plan(future::sequential)
  # The original SQL selects the latest complete paired gas by each cutoff.
  # Derive changes from those exact model inputs, not from any later sample.
  bg_fields <- c("paired_bg_n_by_12h","paired_bg_n_by_24h","new_paired_bg_n_12_24h",
    "new_paired_bg_available_12_24h","m24_bg_carried_forward_from_12h",
    "ph_change_12_to_24h","pco2_change_12_to_24h")
  source_fields <- unique(c(unlist(original,use.names=FALSE),bg_fields))
  load_data <- function(db,pred,n,p,events,keys) {
    d <- readRDS(paths[[db]])
    check(paste(db,"R0 metadata"),is.data.frame(d)&&nrow(d)==n&&ncol(d)==p&&!anyDuplicated(names(d))&&
      identical(attr(d,"R0_version"),"R0_FINAL_SCHEMA_20261129_v1")&&identical(attr(d,"cohort"),db)&&
      identical(attr(d,"model_specs"),original)&&identical(attr(d,"outcome_var"),outcome))
    req(d,c(keys,source_fields,outcome,"landmark_hour",if(db=="EICU")"hospitalid"),db)
    req(pred,c(keys,"y_true","landmark_hour",if(db=="EICU")"hospitalid"),paste(db,"R2"))
    key <- function(z) do.call(paste,c(lapply(z[keys],as.character),sep="|"))
    check(paste(db,"unique complete identifiers"),!anyNA(d[keys])&&!anyNA(pred[keys])&&!anyDuplicated(key(d))&&!anyDuplicated(key(pred))&&nrow(pred)==n)
    ix <- match(key(pred),key(d))
    check(paste(db,"exact R2 membership and row order"),!anyNA(ix)&&identical(ix,seq_len(n)))
    y <- nnum(d[[outcome]])
    check(paste(db,"locked landmark and outcome"),all(y%in%c(0,1))&&sum(y)==events&&same_num(y,pred$y_true)&&
      all(nnum(d$landmark_hour)==24L)&&all(nnum(pred$landmark_hour)==24L))
    if(db=="EICU")check("eICU hospital alignment",!anyNA(d$hospitalid)&&same_num(d$hospitalid,pred$hospitalid)&&length(unique(nnum(d$hospitalid)))==172L)
    # Keep only locked predictor and trajectory sources, endpoint and cluster.
    z <- d[,unique(c(keys,source_fields,outcome,if(db=="EICU")"hospitalid")),drop=FALSE]
    for(v in c(source_fields,outcome,if(db=="EICU")"hospitalid")) z[[v]] <- nnum(z[[v]])
    z[[outcome]] <- as.integer(z[[outcome]])
    z
  }
  dm <- load_data("MIMIC",r2$mimic_predictions,1009L,723L,201L,c("subject_id","hadm_id","stay_id"))
  de <- load_data("EICU",r2$eicu_predictions,2112L,1147L,249L,c("uniquepid","patienthealthsystemstayid","patientunitstayid"))
  yM <- dm[[outcome]]; yE <- de[[outcome]]; clusters <- as.character(de$hospitalid); uc <- unique(clusters)
  expected_missing <- list(MIMIC=c(0,0,0,0,4,3,7,6,35,0,0,0,0,0,3,3,4,3,3,0),
    EICU=c(0,0,0,0,32,231,44,660,243,0,0,0,0,0,26,215,38,570,58,0))
  for(db in c("MIMIC","EICU")) {
    d <- if(db=="MIMIC")dm else de
    check(paste(db,"original predictor missingness"),same_num(vapply(unlist(original,use.names=FALSE),function(v)sum(!is.finite(d[[v]])),numeric(1)),expected_missing[[db]]))
    check(paste(db,"original binary predictors"),all(vapply(d[eng$binary_predictors],function(x)all(x%in%c(0,1)),logical(1))))
  }
  # Exact fold vector from R2, independently replayed.
  fold <- r2$foldid_full
  check("R2 shared final fold vector",identical(as.integer(fold),eng$make_stratified_foldid(yM,k=10L,seed=seed+3000L)))
  metrics <- c("AUC","AUPRC","Brier","Scaled_Brier","Calibration_intercept","Calibration_slope","Observed_event_rate","Mean_predicted_risk","O_E_ratio")
  mainmetrics <- metrics[1:4]
  pM <- cbind(M12_L24=r2$mimic_predictions$pred_M12_L24_apparent,M24_L24=r2$mimic_predictions$pred_M24_L24_apparent)
  pE <- cbind(M12_L24=r2$eicu_predictions$pred_M12_L24,M24_L24=r2$eicu_predictions$pred_M24_L24)
  metric_vec <- function(y,p) {
    if(length(y)!=length(p)||any(!is.finite(p))||any(p<=0|p>=1)||!all(y%in%c(0,1)))stop("Invalid prediction vector")
    z <- eng$calc_metrics(y,p)[metrics]
    if(any(!is.finite(z)))stop("Nonfinite performance metric")
    z
  }
  app0 <- r2$apparent_metric_matrix[primary,metrics,drop=FALSE]; ext0 <- r2$external_point_metric_matrix[primary,metrics,drop=FALSE]
  corr0 <- r2$corrected_metric_matrix[primary,metrics,drop=FALSE]
  i0 <- r2$metric_optimism_array[,primary,metrics,drop=FALSE]; e0 <- r2$external_metric_array[,primary,metrics,drop=FALSE]
  check("R2 original point metric verification",same_num(t(apply(pM,2,function(p)metric_vec(yM,p))),app0)&&same_num(t(apply(pE,2,function(p)metric_vec(yE,p))),ext0))
  check("R2 arrays and optimism identity",identical(dim(i0),c(200L,2L,9L))&&identical(dim(e0),c(500L,2L,9L))&&
    all(is.finite(i0))&&all(is.finite(e0))&&same_num(app0-apply(i0,c(2,3),mean),corr0))
  r2_original_perf <- r2$primary_performance
  r2_original_inc <- r2$primary_incremental
  # Check the baseline reporting interface before spending hours on new fits.
  check("R2 original reporting table structure",nrow(r2_original_perf)==36L&&nrow(r2_original_inc)==8L&&
    all(c("dataset","model","metric","estimate","lower_95CI","upper_95CI")%in%names(r2_original_perf))&&
    all(c("dataset","metric","estimate","lower_95CI","upper_95CI")%in%names(r2_original_inc)))
  base_rows <- rows(lapply(primary,function(nm)rows(lapply(metrics,function(mt){
    data.frame(dataset=c("MIMIC-IV","eICU-CRD"),model=nm,metric=mt,estimate=c(corr0[nm,mt],ext0[nm,mt]),
      lower_95CI=c(NA_real_,eng$quantile_safe(e0[,nm,mt],.025)),upper_95CI=c(NA_real_,eng$quantile_safe(e0[,nm,mt],.975)))
  }))))
  bi <- match(paste(base_rows$dataset,base_rows$model,base_rows$metric),paste(r2_original_perf$dataset,r2_original_perf$model,r2_original_perf$metric))
  check("R2 reporting baseline reconciled before new fitting",!anyNA(bi)&&same_num(base_rows$estimate,r2_original_perf$estimate[bi])&&
    same_num(base_rows$lower_95CI,r2_original_perf$lower_95CI[bi])&&same_num(base_rows$upper_95CI,r2_original_perf$upper_95CI[bi]))
  # Original models and their resampling metrics remain frozen.
  rm(r2);invisible(gc())

  msg("Step 2/6: construct and audit the five trajectory features")
  added <- c("delta_ph_12_24","delta_pco2_12_24","new_bg_12_24","imv_0_to_1","imv_1_to_0")
  added_binary <- added[3:5]
  # Only the local engine's binary feature registry changes; original source file untouched.
  eng$binary_predictors <- unique(c(eng$binary_predictors,added_binary))
  derive <- function(d,db) {
    nn <- d$new_paired_bg_n_12_24h; n12 <- d$paired_bg_n_by_12h; n24 <- d$paired_bg_n_by_24h
    flag <- d$new_paired_bg_available_12_24h; carry <- d$m24_bg_carried_forward_from_12h
    check(paste(db,"complete and consistent BG process fields"),
      all(is.finite(c(nn,n12,n24,flag,carry)))&&all(n12>=1&n24>=n12&nn>=0)&&
      all(n12==floor(n12)&n24==floor(n24)&nn==floor(nn))&&all(n24-n12==nn)&&
      all(flag%in%c(0,1))&&all(carry%in%c(0,1))&&all(flag==as.integer(nn>0))&&all(flag+carry==1))
    check(paste(db,"locked new-pair counts"),sum(flag)==(if(db=="MIMIC")615L else 943L))
    dp <- d$m24_ph-d$m12_ph; dc <- d$m24_pco2-d$m12_pco2
    check(paste(db,"derived deltas match original SQL"),same_num(dp,d$ph_change_12_to_24h,1e-8)&&
      same_num(dc,d$pco2_change_12_to_24h,1e-8))
    check(paste(db,"carried-forward BG has zero recorded change"),all(abs(dp[flag==0])<1e-8)&&all(abs(dc[flag==0])<1e-8))
    # Retain actual numerical differences for new pairs; set exact zero for carry-forward.
    d$delta_ph_12_24 <- ifelse(flag==1,dp,0)
    d$delta_pco2_12_24 <- ifelse(flag==1,dc,0)
    d$new_bg_12_24 <- as.integer(flag)
    a <- d$imv_status_12h; b <- d$imv_status_24h
    check(paste(db,"complete original IMV states"),all(a%in%c(0,1))&&all(b%in%c(0,1)))
    d$imv_0_to_1 <- as.integer(a==0&b==1)
    d$imv_1_to_0 <- as.integer(a==1&b==0)
    # Current IMV plus the two transition dummies uniquely identifies all four
    # trajectories: (0,0,0)=00, (1,1,0)=01, (0,0,1)=10, (1,0,0)=11.
    check(paste(db,"IMV transition coding reversible"),all(a==b-d$imv_0_to_1+d$imv_1_to_0)&&
      !any(d$imv_0_to_1==1&d$imv_1_to_0==1))
    tt <- c(sum(a==0&b==0),sum(a==0&b==1),sum(a==1&b==0),sum(a==1&b==1))
    te <- c(sum(d[[outcome]][a==0&b==0]),sum(d[[outcome]][a==0&b==1]),sum(d[[outcome]][a==1&b==0]),sum(d[[outcome]][a==1&b==1]))
    expect_n <- if(db=="MIMIC")c(480,26,147,356)else c(1570,22,89,431)
    expect_e <- if(db=="MIMIC")c(48,6,22,125)else c(154,4,5,86)
    check(paste(db,"locked IMV transition counts and events"),same_num(tt,expect_n)&&same_num(te,expect_e))
    check(paste(db,"all trajectory features observed and binary flags valid"),
      all(vapply(d[added],function(x)all(is.finite(x)),logical(1)))&&
      all(vapply(d[added_binary],function(x)all(x%in%c(0,1)),logical(1))))
    d
  }
  dm <- derive(dm,"MIMIC");de <- derive(de,"EICU")
  specs <- list(Trajectory24=c(original$M24_L24,added))
  v <- specs$Trajectory24
  check("Exactly ten original 24-h terms and five new terms",length(v)==15L&&!anyDuplicated(v)&&
    identical(v[1:10],original$M24_L24)&&identical(v[11:15],added)&&!outcome%in%v&&all(v%in%names(dm))&&all(v%in%names(de)))
  # No event-dependent feature selection, no use of 12-h GCS/vitals, no NIV
  # transition flag (database-specific ascertainment and sparse transitions).
  # The earlier IMV state is represented implicitly by the three IMV terms.
  all_specs <- c(original,specs)
  definitions <- c(delta_ph_12_24="Latest paired pH by 24h minus latest paired pH by 12h; zero if carried forward",
    delta_pco2_12_24="Latest paired PaCO2 by 24h minus latest paired PaCO2 by 12h; zero if carried forward (mmHg)",
    new_bg_12_24="At least one new complete paired pH-PaCO2 record in (12,24]h",
    imv_0_to_1="IMV absent at 12h and present at 24h",imv_1_to_0="IMV present at 12h and absent at 24h")
  spec_rows <- rows(lapply(names(all_specs),function(nm){vv<-all_specs[[nm]];dd<-unname(definitions[vv]);dd[is.na(dd)]<-"Locked R2 predictor definition"
    data.frame(model=nm,predictor_order=seq_along(vv),predictor=vv,definition=dd,
      type=ifelse(vv%in%eng$binary_predictors,"Binary","Continuous"),
      source=ifelse(vv%in%added,"Derived from original R0 paired cutoff fields","Original R2"))}))
  missing_rows <- rows(lapply(c("MIMIC","EICU"),function(db){d<-if(db=="MIMIC")dm else de
    rows(lapply(names(all_specs),function(nm){vv<-all_specs[[nm]]
      data.frame(cohort=db,model=nm,predictor=vv,n=nrow(d),missing=vapply(d[vv],function(x)sum(!is.finite(x)),integer(1)),
        missing_pct=100*vapply(d[vv],function(x)mean(!is.finite(x)),numeric(1))) })) }))
  # Descriptive audit: all patients, new-pair vs carried-forward separately.
  # No-new-pair zero changes must not be interpreted as observed stability.
  bg_summary <- rows(lapply(c("MIMIC","EICU"),function(db){d<-if(db=="MIMIC")dm else de
    rows(lapply(c("All","No new pair","New pair"),function(gr){
      ix<-if(gr=="All")rep(TRUE,nrow(d))else d$new_bg_12_24==as.integer(gr=="New pair")
      rows(lapply(c("delta_ph_12_24","delta_pco2_12_24","new_paired_bg_n_12_24h"),function(f){z<-d[[f]][ix]
        data.frame(cohort=db,group=gr,variable=f,n=sum(ix),events=sum(d[[outcome]][ix]),mortality_pct=100*mean(d[[outcome]][ix]),
          mean=mean(z),sd=sd(z),median=median(z),q1=unname(quantile(z,.25)),q3=unname(quantile(z,.75)),
          n_negative=sum(z< -1e-10),n_zero=sum(abs(z)<=1e-10),n_positive=sum(z>1e-10),min=min(z),max=max(z)) })) })) }))
  imv_summary <- rows(lapply(c("MIMIC","EICU"),function(db){d<-if(db=="MIMIC")dm else de
    rows(lapply(0:1,function(a)rows(lapply(0:1,function(b){ix<-d$imv_status_12h==a&d$imv_status_24h==b
      data.frame(cohort=db,imv_12h=a,imv_24h=b,transition=paste0(a," -> ",b),n=sum(ix),pct=100*mean(ix),
        events=sum(d[[outcome]][ix]),mortality_pct=100*mean(d[[outcome]][ix]),new_bg_n=sum(d$new_bg_12_24[ix]),
        new_bg_pct=100*mean(d$new_bg_12_24[ix])) })))) }))
  signature <- list(version=version,public_release_revision=public_release_revision,mode=run_mode,hash=input_hash,model_specs=specs,original=original,seed=seed,
    m=m,maxit=maxit,ni=ni,ne=ne,R=R.version.string,platform=R.version$platform,RNG=RNGkind(),packages=pv,
    trajectory_definition="24h ten original predictors + recorded paired gas changes + new gas flag + two IMV transition indicators",
    fold_schedule="R2 full and grouped folds",mi_schedule="R2 24h schedule",binary_predictors=eng$binary_predictors)
  sigpath <- file.path(cpdir,"signature.rds");eng$recover_checkpoint(sigpath)
  if(file.exists(sigpath)) check("Checkpoint signature unchanged",identical(readRDS(sigpath),signature),
    "If deliberately restarting, set COPD_R5_RESTART_CHECKPOINTS=1; otherwise keep inputs/settings unchanged") else {
    check("No orphan checkpoints",!length(list.files(cpdir)))
    eng$save_checkpoint(signature,sigpath)
  }
  # Exact R2 resampling index replay; every draw checked against saved R2 metrics.
  drawM <- lapply(seq_len(ni),function(i){set.seed(seed+100000L+i);sample(seq_along(yM),length(yM),replace=TRUE)})
  drawE <- lapply(seq_len(ne),function(i){set.seed(seed+400000L+i);sc<-sample(uc,length(uc),replace=TRUE);unlist(lapply(sc,function(cl)which(clusters==cl)),use.names=FALSE)})
  replay <- rbind(rows(lapply(seq_len(ni),function(i) {
    ix <- drawM[[i]];prev <- mean(yM[ix]);ref <- i0[i,primary,"Observed_event_rate"]+mean(yM)
    data.frame(cohort="MIMIC-IV",iteration=i,n=length(ix),events=sum(yM[ix]),event_rate=prev,R2_event_rate=unname(ref[1]),max_abs_difference=max(abs(ref-prev)))
  })),rows(lapply(seq_len(ne),function(i) {
    ix <- drawE[[i]];prev <- mean(yE[ix]);ref <- e0[i,primary,"Observed_event_rate"]
    data.frame(cohort="eICU-CRD",iteration=i,n=length(ix),events=sum(yE[ix]),event_rate=prev,R2_event_rate=unname(ref[1]),max_abs_difference=max(abs(ref-prev)))
  })))
  check("Every R2 replay event rate matches",nrow(replay)==ni+ne&&all(replay$max_abs_difference<1e-12))
  # Freeze grouped fold vectors before variant fitting; duplicates share a fold.
  foldsM <- lapply(seq_len(ni),function(i)eng$make_grouped_stratified_foldid(yM[drawM[[i]]],drawM[[i]],k=10L,seed=seed+200000L+i))
  check("Every bootstrap grouped CV fold valid",all(vapply(seq_len(ni),function(i){
    f<-foldsM[[i]];ix<-drawM[[i]];length(f)==length(ix)&&length(unique(f))==10L&&
      all(vapply(split(f,ix),function(x)length(unique(x))==1L,logical(1)))},logical(1))))
  write.csv(bg_summary,file.path(tabdir,"BG_TRAJECTORY.csv"),row.names=FALSE)
  write.csv(imv_summary,file.path(tabdir,"IMV_TRANSITIONS.csv"),row.names=FALSE)
  write.csv(replay,file.path(tabdir,"BOOTSTRAP_REPLAY.csv"),row.names=FALSE)
  msg("Step 3/6: augmented model MI, ridge, internal and external validation")
  # Model-specific MI; only the 15 chosen columns plus the protected endpoint.
  # The engine checks observed values unchanged, outcome never imputed or used.
  run_mi <- function(d,v,s,context) {
    x <- eng$run_mice_imputation(df=d,variables=v,outcome=outcome,dataset_name=context,m=m,maxit=maxit,
      seed=s,donors=5L,include_outcome_as_predictor=FALSE,print_flag=FALSE)
    pm <- x$mids$predictorMatrix
    if(!identical(names(x$mids$data),c(outcome,v))||!setequal(colnames(pm),c(outcome,v))||
       !setequal(rownames(pm),c(outcome,v))||any(pm[,outcome]!=0)||any(pm[outcome,]!=0)||length(x$completed)!=m)
      stop(context,": actual MI matrix/column set is not the intended restricted specification")
    if(!all(added%in%names(x$mids$method))||any(x$mids$method[added]!="")) stop(context,": complete trajectory features were targeted for imputation")
    x
  }
  matrix_audit <- function(x,nm,db) {
    pm <- x$mids$predictorMatrix
    data.frame(model=nm,cohort=db,target=rep(rownames(pm),times=ncol(pm)),auxiliary=rep(colnames(pm),each=nrow(pm)),used=as.integer(pm))
  }
  methods_audit <- function(x,nm,db) data.frame(model=nm,cohort=db,variable=names(x$mids$method),method=unname(x$mids$method))
  event_audit <- function(x,nm,db) {
    z <- x$mids$loggedEvents
    if(is.null(z)||!nrow(z))return(data.frame(model=nm,cohort=db,it=NA_integer_,im=NA_integer_,dep="",meth="",out="No logged events"))
    data.frame(model=nm,cohort=db,it=z$it,im=z$im,dep=as.character(z$dep),meth=as.character(z$meth),out=as.character(z$out))
  }
  # Store only aggregated MICE event categories (never case identifiers).
  event_types <- function(x) {
    z <- x$logged_events
    if(is.null(z)||!nrow(z)) return(character())
    paste(as.character(z$dep),as.character(z$meth),as.character(z$out),sep=" | ")
  }
  event_counts <- function(draws,stage) {
    z <- unlist(lapply(draws,function(x)x$event_types),use.names=FALSE)
    if(!length(z))return(data.frame(stage=stage,event="No logged events",count=0L))
    t <- table(z);data.frame(stage=stage,event=names(t),count=as.integer(t))
  }
  # Full-cohort fitted model parameters, for future reproducibility; no IDs.
  pars <- function(fit,nm) rows(lapply(seq_along(fit$fits),function(i){
    f <- fit$fits[[i]]; co <- as.matrix(coef(f$cvfit,s=f$selected_lambda));v<-f$predictors
    stopifnot(identical(rownames(co),c("(Intercept)",v)),all(is.finite(co)),all(f$scale>0),is.finite(f$selected_lambda))
    br <- as.numeric(co[-1,1])/as.numeric(f$scale); ar <- co[1,1]-sum(br*f$center)
    data.frame(model=nm,imputation=i,term=c("(Intercept)",v),beta_standardized=as.numeric(co[,1]),
      center=c(NA_real_,as.numeric(f$center)),scale=c(NA_real_,as.numeric(f$scale)),beta_original_units=c(ar,br),lambda=f$selected_lambda)
  }))
  run_variant <- function(nm,v) {
    cutoff_i <- 2L # same 24-h seed schedule as the locked R2 comparator
    md <- dm[,c(outcome,v),drop=FALSE]; ed <- de[,c(outcome,v),drop=FALSE]
    fp <- file.path(cpdir,paste0(nm,"_full.rds"));eng$recover_checkpoint(fp)
    if(file.exists(fp)) {
      full <- readRDS(fp)
      if(!identical(full$model,nm)||!identical(full$spec,v)||!identical(full$signature,signature))stop("Invalid full-fit checkpoint: ",nm)
      msg(nm,": loaded completed full fit")
    } else {
      msg(nm,": full-cohort MICE and MIMIC ridge fits")
      miM <- run_mi(md,v,seed+1000L+cutoff_i,paste(nm,"MIMIC full"))
      miE <- run_mi(ed,v,seed+2000L+cutoff_i,paste(nm,"eICU full"))
      fit <- eng$fit_mi_model_set(miM$completed,v,outcome,fold,lambda_choice="lambda.min")
      pm <- eng$predict_mi_model_set(fit,miM$completed);pe <- eng$predict_mi_model_set(fit,miE$completed)
      full <- list(model=nm,spec=v,signature=signature,fit=fit,completedM=miM$completed,
        pM=pm,pE=pe,app=metric_vec(yM,pm),ext=metric_vec(yE,pe),parameters=pars(fit,nm),
        mi_matrix=rbind(matrix_audit(miM,nm,"MIMIC"),matrix_audit(miE,nm,"EICU")),
        mi_methods=rbind(methods_audit(miM,nm,"MIMIC"),methods_audit(miE,nm,"EICU")),
        mi_events=rbind(event_audit(miM,nm,"MIMIC"),event_audit(miE,nm,"EICU")))
      eng$save_checkpoint(full,fp);rm(miM,miE,fit);invisible(gc())
    }
    stopifnot(length(full$fit$fits)==m,length(full$completedM)==m,identical(full$fit$predictors,v),
      same_num(metric_vec(yM,full$pM),full$app),same_num(metric_vec(yE,full$pE),full$ext))
    # Checkpoint workers consume precomputed draws/folds; model-specific MI
    # uses the original R2 24-h seed schedule.
    iw <- function(i) tryCatch({
      ix <- drawM[[i]]; d <- md[ix,,drop=FALSE];yb <- yM[ix]
      mi <- run_mi(d,v,seed+300000L+i*10L+cutoff_i,paste(nm,"internal",i))
      fitb <- eng$fit_mi_model_set(mi$completed,v,outcome,foldsM[[i]],lambda_choice="lambda.min")
      a <- metric_vec(yb,eng$predict_mi_model_set(fitb,mi$completed)); b <- metric_vec(yM,eng$predict_mi_model_set(fitb,full$completedM))
      list(ok=TRUE,iteration=i,train=a,test=b,logged=if(is.null(mi$logged_events))0L else nrow(mi$logged_events),event_types=event_types(mi))
    },error=function(e)list(ok=FALSE,iteration=i,error=conditionMessage(e)))
    ew <- function(i) tryCatch({
      ix <- drawE[[i]];d <- ed[ix,,drop=FALSE];yb <- yE[ix]
      mi <- run_mi(d,v,seed+500000L+i*10L+cutoff_i,paste(nm,"external",i))
      a <- metric_vec(yb,eng$predict_mi_model_set(full$fit,mi$completed))
      list(ok=TRUE,iteration=i,metric=a,logged=if(is.null(mi$logged_events))0L else nrow(mi$logged_events),event_types=event_types(mi))
    },error=function(e)list(ok=FALSE,iteration=i,error=conditionMessage(e)))
    # Save successful batches, retry only failed/missing iterations on rerun.
    ir <- eng$run_checkpointed_batches(seq_len(ni),iw,file.path(cpdir,paste0(nm,"_internal.rds")),10L,workers>1L,paste(nm,"internal"))
    verify_draws <- function(r,n,stage) {
      valid <- length(r)==n&&all(vapply(r,function(x)isTRUE(x$ok),logical(1)))
      if(!valid) {
        bad<-Filter(function(x)!isTRUE(x$ok),r)
        if(length(bad))write.csv(rows(lapply(bad,function(x)data.frame(model=nm,stage=stage,iteration=x$iteration,error=x$error))),
          file.path(out_dir,paste0("R5_FAILED_DRAWS_",nm,"_",stage,".csv")),row.names=FALSE)
        stop(nm," ",stage,": not all draws successful. Rerun with unchanged inputs to retry failed draws.")
      }
      if(!identical(as.integer(vapply(r,function(x)x$iteration,numeric(1))),seq_len(n)))stop("Checkpoint iteration order mismatch")
    }
    verify_draws(ir,ni,"internal")
    er <- eng$run_checkpointed_batches(seq_len(ne),ew,file.path(cpdir,paste0(nm,"_external.rds")),5L,workers>1L,paste(nm,"external"))
    verify_draws(er,ne,"external")
    train <- do.call(rbind,lapply(ir,function(x)x$train[metrics]));test <- do.call(rbind,lapply(ir,function(x)x$test[metrics]))
    ext <- do.call(rbind,lapply(er,function(x)x$metric[metrics]));opt <- train-test
    stopifnot(all(is.finite(opt)),all(is.finite(ext)),same_num(train[,"Observed_event_rate"],replay$event_rate[seq_len(ni)]),
      same_num(test[,"Observed_event_rate"],rep(mean(yM),ni)),same_num(ext[,"Observed_event_rate"],replay$event_rate[ni+seq_len(ne)]))
    # Retain compact aggregate metrics and private full predictions/fits. Do not
    # collect bootstrap fits (large) or patient data in the public workbook.
    ans <- list(app=full$app,corrected=full$app-colMeans(opt),ext=full$ext,optimism=opt,external=ext,
      pM=full$pM,pE=full$pE,parameters=full$parameters,mi_matrix=full$mi_matrix,mi_methods=full$mi_methods,mi_events=full$mi_events,
      boot_events=rbind(event_counts(ir,"Internal"),event_counts(er,"External")),
      bootlog=data.frame(model=nm,internal_success=ni,external_success=ne,
        internal_mi_logged_events=sum(vapply(ir,function(x)x$logged,numeric(1))),external_mi_logged_events=sum(vapply(er,function(x)x$logged,numeric(1))),
        fits=m,probabilities_per_patient=m*m))
    msg(nm,": complete (",ni,"/",ne," successful draws)")
    ans
  }
  variants <- setNames(vector("list",length(specs)),names(specs))
  for(nm in names(specs)) {
    variants[[nm]] <- run_variant(nm,specs[[nm]])
    check(paste(nm,"all full fits, MI and draws valid"),all(is.finite(variants[[nm]]$corrected))&&all(is.finite(variants[[nm]]$ext))&&
      variants[[nm]]$bootlog$internal_success==ni&&variants[[nm]]$bootlog$external_success==ne&&variants[[nm]]$bootlog$fits==m)
    write.csv(rows(lapply(variants[!vapply(variants,is.null,logical(1))],function(x)x$bootlog)),file.path(tabdir,"MODEL_PROGRESS.csv"),row.names=FALSE)
    write.csv(qc,file.path(out_dir,"R5_QC_partial.csv"),row.names=FALSE)
    invisible(gc())
  }

  msg("Step 4/6: performance and paired added-value contrasts")
  res <- c(setNames(lapply(primary,function(nm)list(app=app0[nm,metrics],corrected=corr0[nm,metrics],ext=ext0[nm,metrics],
    optimism=i0[seq_len(ni),nm,metrics,drop=FALSE][,1,],external=e0[seq_len(ne),nm,metrics,drop=FALSE][,1,],pM=pM[,nm],pE=pE[,nm])),primary),variants)
  ci <- function(x)c(lower_95CI=eng$quantile_safe(x,.025),upper_95CI=eng$quantile_safe(x,.975))
  getpoint <- function(nm,db,mt)if(db=="MIMIC-IV")unname(res[[nm]]$corrected[mt])else unname(res[[nm]]$ext[mt])
  ns <- c("MIMIC-IV"=length(yM),"eICU-CRD"=length(yE));es<-c("MIMIC-IV"=sum(yM),"eICU-CRD"=sum(yE))
  perf <- rows(lapply(names(res),function(nm)rows(lapply(names(ns),function(db)rows(lapply(metrics,function(mt){
    bounds<-if(db=="eICU-CRD")ci(if(nm%in%primary)e0[,nm,mt]else res[[nm]]$external[,mt])else c(NA_real_,NA_real_)
    data.frame(dataset=db,model=nm,metric=mt,n=unname(ns[db]),events=unname(es[db]),estimate=getpoint(nm,db,mt),
      lower_95CI=unname(bounds[1]),upper_95CI=unname(bounds[2]),bootstrap_n=if(nm%in%primary)if(db=="MIMIC-IV")200L else 500L else if(db=="MIMIC-IV")ni else ne,
      validation=if(db=="MIMIC-IV")"Optimism-corrected point estimate"else"Hospital-cluster percentile CI; frozen MIMIC fit")
  }))))))
  keep <- perf[perf$model%in%primary,];mi<-match(paste(keep$dataset,keep$model,keep$metric),paste(r2_original_perf$dataset,r2_original_perf$model,r2_original_perf$metric))
  check("R2 performance estimates and intervals preserved",!anyNA(mi)&&same_num(keep$estimate,r2_original_perf$estimate[mi])&&
    same_num(keep$lower_95CI,r2_original_perf$lower_95CI[mi])&&same_num(keep$upper_95CI,r2_original_perf$upper_95CI[mi]))
  pairs<-data.frame(analysis=c("Trajectory_added_value","Primary_24_vs_12","Trajectory_vs_12_context"),
    earlier=c("M24_L24","M12_L24","M12_L24"),later=c("Trajectory24","M24_L24","Trajectory24"),
    role=c("Main exploratory comparison: added trajectory information","Locked R2 context","Secondary descriptive comparison"))
  direction<-function(mt)if(mt=="Brier")-1 else 1
  metric_label<-c(AUC="Delta_AUC",AUPRC="Delta_AUPRC",Brier="Brier_reduction",Scaled_Brier="Delta_Scaled_Brier")
  paired<-rows(lapply(seq_len(nrow(pairs)),function(j)rows(lapply(names(ns),function(db)rows(lapply(mainmetrics,function(mt){
    a<-pairs$earlier[j];b<-pairs$later[j];pt<-direction(mt)*(getpoint(b,db,mt)-getpoint(a,db,mt))
    if(db=="MIMIC-IV"&&run_mode=="final"){
      ap<-direction(mt)*(res[[b]]$app[mt]-res[[a]]$app[mt]);op<-direction(mt)*(res[[b]]$optimism[,mt]-res[[a]]$optimism[,mt]);stopifnot(abs(pt-(ap-mean(op)))<1e-10)
    }
    bounds<-if(db=="eICU-CRD")ci(direction(mt)*(if(a%in%primary&&b%in%primary)e0[,b,mt]-e0[,a,mt]else res[[b]]$external[,mt]-res[[a]]$external[,mt]))else c(NA_real_,NA_real_)
    data.frame(dataset=db,analysis=pairs$analysis[j],reference=a,comparison=b,metric=unname(metric_label[mt]),
      reference_estimate=getpoint(a,db,mt),comparison_estimate=getpoint(b,db,mt),estimate=pt,
      lower_95CI=unname(bounds[1]),upper_95CI=unname(bounds[2]),n=unname(ns[db]),events=unname(es[db]),role=pairs$role[j])
  }))))))
  # Reconcile the locked R2 paired estimates by metric and cohort.
  for(db in names(ns)){
    x<-paired[paired$dataset==db&paired$analysis=="Primary_24_vs_12",]
    rr<-r2_original_inc[r2_original_inc$dataset==db,]
    ix<-match(x$metric,rr$metric)
    check(paste(db,"R2 paired gains preserved"),nrow(rr)==4L&&!anyNA(ix)&&
      same_num(x$estimate,rr$estimate[ix])&&same_num(x$lower_95CI,rr$lower_95CI[ix])&&same_num(x$upper_95CI,rr$upper_95CI[ix]))
  }
  # No ranking or selection of models according to these results.
  msg("Step 5/6: assemble manuscript tables and audit files")
  format_ci<-function(x,l,u,d=3L)if(is.finite(l)&&is.finite(u))sprintf(paste0("%.",d,"f (%.",d,"f to %.",d,"f)"),x,l,u)else sprintf(paste0("%.",d,"f"),x)
  wide_perf<-function(metric_set)rows(lapply(names(ns),function(db)rows(lapply(names(res),function(nm){
    q<-perf[perf$dataset==db&perf$model==nm,,drop=FALSE]
    o<-data.frame(dataset=db,model=nm,n=q$n[1],events=q$events[1]);for(mt in metric_set){x<-q[q$metric==mt,,drop=FALSE];stopifnot(nrow(x)==1L);o[[mt]]<-format_ci(x$estimate,x$lower_95CI,x$upper_95CI)};o
  }))))
  perf_table<-wide_perf(mainmetrics);cal_table<-wide_perf(c("O_E_ratio","Calibration_intercept","Calibration_slope","Mean_predicted_risk"))
  boot_qc<-rbind(data.frame(model=primary,internal_success=200L,external_success=500L,internal_mi_logged_events=NA_real_,external_mi_logged_events=NA_real_,fits=20L,probabilities_per_patient=400L),
    rows(lapply(variants,function(x)x$bootlog)))
  all_params<-rows(lapply(variants,function(x)x$parameters))
  check("All trajectory coefficient sets complete",nrow(all_params)==m*16L&&all(is.finite(all_params$beta_standardized))&&all(is.finite(all_params$beta_original_units))&&all(is.finite(all_params$lambda)))
  coef_summary<-rows(lapply(split(all_params,list(all_params$model,all_params$term),drop=TRUE),function(z)data.frame(model=z$model[1],term=z$term[1],
    n_fits=nrow(z),mean_standardized=mean(z$beta_standardized),sd_standardized=sd(z$beta_standardized),
    min_standardized=min(z$beta_standardized),max_standardized=max(z$beta_standardized))))
  optimism_audit<-rows(lapply(names(res),function(nm)data.frame(model=nm,metric=metrics,apparent=as.numeric(res[[nm]]$app[metrics]),
    mean_optimism=as.numeric(res[[nm]]$app[metrics]-res[[nm]]$corrected[metrics]),corrected=as.numeric(res[[nm]]$corrected[metrics]))))
  mi_matrices<-rows(lapply(variants,function(x)x$mi_matrix));mi_methods<-rows(lapply(variants,function(x)x$mi_methods));mi_events<-rows(lapply(variants,function(x)x$mi_events))
  check("All full-fit MICE matrices exclude outcome",all(mi_matrices$used[mi_matrices$target==outcome|mi_matrices$auxiliary==outcome]==0L))
  check("Trajectory columns are fully observed and not imputed",all(mi_methods$method[mi_methods$variable%in%added]==""))
  check("All planned performance and contrast rows produced",nrow(perf)==3L*2L*9L&&nrow(paired)==3L*2L*4L&&nrow(imv_summary)==8L&&nrow(bg_summary)==18L)
  nlog<-sum(mi_events$out!="No logged events")+sum(boot_qc$internal_mi_logged_events,boot_qc$external_mi_logged_events,na.rm=TRUE)
  qc<-rbind(qc,data.frame(check="MICE logged events review",status=if(nlog==0)"PASS"else"REVIEW",detail=paste("Total logged events (full MI and bootstrap):",nlog,"; inspect MI_EVENTS, BOOT_MI_EVENTS and BOOTSTRAP_QC; logged events are not automatic fitting failures")))
  notes<-data.frame(topic=c("Mode","Design","Main comparison","New features","No newer paired gas","IMV transition interpretation","No NIV transition","MI","Validation","Uncertainty","Paired replay","Exploratory interpretation","Privacy"),
    detail=c(if(run_mode=="final")"Formal M20 / 200 / 500"else"SMOKE ONLY - NOT FOR PUBLICATION; primary values retained; new model reduced MI/bootstrap",
      "Same 24-h landmark, eligibility, original 10 predictors and 28-day post-landmark in-hospital mortality endpoint",
      "Trajectory24 versus original 24-h model; original 12/24 models retained without refitting",
      "Latest paired pH/PaCO2 differences (24 minus 12), new-pair flag, 0-to-1 and 1-to-0 IMV indicators; original 24-h IMV distinguishes stable states",
      "Carry-forward implies zero recorded change, not verified physiological stability. The new-pair flag differentiates a repeated record from a new measurement with zero change",
      "Two cutoff states; not verified start/stop times, extubation, or treatment effects. Source and timing limitations of original IMV predictor also apply",
      "NIV-to-IMV not included: inconsistent NIV documentation between databases and sparse recorded transitions",
      "Model-specific outcome-excluded MICE in both cohorts; complete trajectory terms can inform imputation of other included predictors; 20x20 mean of probabilities. Added-value contrast reflects the entire augmented pipeline, not isolated causal effects of the five terms",
      "Internal patient bootstrap repeats MI, scaling, grouped CV and ridge; external hospital bootstrap repeats outcome-free MI, MIMIC fits frozen",
      "Internal optimism-corrected point estimates only; external percentile CIs type 6 conditional on fitted development models; no multiplicity adjustment",
      "Same R2 seeds, row and hospital order, and folds; all replay event rates checked. Different feature sets may produce different imputations and selected penalties",
      "One prespecified revision-stage exploratory model; no performance-dependent selection. A lack of clear improvement is not proof of equivalence; no causal interpretation of treatment states or blood gas changes",
      "Keep Private and Checkpoints local; review aggregate and parameter outputs before sharing"))
  runtime<-data.frame(component=c("version","public_release_revision","mode","R","platform","RNG","R0_MIMIC_MD5","R0_EICU_MD5","R2_bundle_MD5","R2_engine_MD5","m","maxit","internal_B","external_B","workers","elapsed_minutes",packages),
    value=c(version,public_release_revision,run_mode,R.version.string,R.version$platform,paste(RNGkind(),collapse=" / "),input_hash,as.character(c(m,maxit,ni,ne,workers)),
      as.character(as.numeric(difftime(Sys.time(),start_time,units="mins"))),unname(pv)))
  cohort_table<-data.frame(dataset=names(ns),n=unname(ns),events=unname(es),mortality_pct=100*unname(es/ns))
  check("R0 and R2 input files unchanged",identical(as.character(tools::md5sum(input_files)),input_hash),
    "An upstream input changed during R5; do not use these results")
  report<-list(QC_CHECKS=qc,COHORTS=cohort_table,MODEL_SPECS=spec_rows,MISSINGNESS=missing_rows,BG_TRAJECTORY=bg_summary,IMV_TRANSITIONS=imv_summary,
    PERFORMANCE_TABLE=perf_table,PERFORMANCE_FULL=perf,CALIBRATION_TABLE=cal_table,PAIRED_DIFFERENCES=paired,BOOTSTRAP_QC=boot_qc,BOOTSTRAP_REPLAY=replay,
    INTERNAL_OPTIMISM=optimism_audit,MODEL_PARAMETERS=all_params,COEFFICIENT_SUMMARY=coef_summary,MI_MATRIX=mi_matrices,MI_METHODS=mi_methods,MI_EVENTS=mi_events,
    BOOT_MI_EVENTS=rows(lapply(variants,function(x)x$boot_events)),
    RUNTIME=runtime,NOTES=notes)
  private_bundle<-list(configuration=signature,cohort_keys=list(MIMIC=dm[c("subject_id","hadm_id","stay_id")],EICU=de[c("uniquepid","patienthealthsystemstayid","patientunitstayid","hospitalid")]),
    outcomes=list(MIMIC=yM,EICU=yE),model_specs=all_specs,results=res,performance=perf,paired=paired,internal_indices=drawM,external_indices=drawE,foldid_full=fold,bootstrap_folds=foldsM)
  eng$save_checkpoint(private_bundle,file.path(privdir,"R5_trajectory_bundle.rds"))
  for(nm in names(report))write.csv(report[[nm]],file.path(tabdir,paste0(nm,".csv")),row.names=FALSE,na="")
  wb<-openxlsx::createWorkbook();header<-openxlsx::createStyle(fgFill="#24415A",fontColour="#FFFFFF",textDecoration="bold",wrapText=TRUE)
  for(nm in names(report)) {
    d<-as.data.frame(report[[nm]],stringsAsFactors=FALSE);stopifnot(!anyDuplicated(names(d)),nchar(nm)<=31L)
    openxlsx::addWorksheet(wb,nm,gridLines=FALSE);openxlsx::writeData(wb,nm,d,headerStyle=header,withFilter=nrow(d)>0L,keepNA=FALSE)
    openxlsx::freezePane(wb,nm,firstRow=TRUE);openxlsx::setRowHeights(wb,nm,rows=1L,heights=30)
    widths<-vapply(seq_along(d),function(j)max(12,min(65,max(c(nchar(names(d)[j])+2,nchar(as.character(d[[j]]))+2),na.rm=TRUE))),numeric(1))
    openxlsx::setColWidths(wb,nm,cols=seq_along(widths),widths=widths)
  }
  outfile<-file.path(out_dir,if(run_mode=="final")"R5_RESULTS.xlsx"else"R5_SMOKE_RESULTS.xlsx")
  openxlsx::saveWorkbook(wb,outfile,overwrite=TRUE);stopifnot(file.exists(outfile),identical(openxlsx::getSheetNames(outfile),names(report)))
  writeLines(capture.output(sessionInfo()),file.path(out_dir,"R5_sessionInfo.txt"))
  msg("Step 6/6: completed, elapsed minutes ",round(as.numeric(difftime(Sys.time(),start_time,units="mins")),2))
  if(run_mode=="final") {
    writeLines(c("R5 COMPUTATION COMPLETE",paste("Version:",version),paste("Public release:",public_release_revision),paste("Completed:",Sys.time()),"Keep Private and Checkpoints local."),file.path(out_dir,"R5_COMPLETE.txt"))
    if(nlog==0)writeLines(c("R5 PASS",paste("Version:",version),paste("QC checks:",nrow(qc)),"All planned fits and draws succeeded. R2 primary values preserved.","PASS concerns computation/QC, not evidence of improved performance.","Keep private outputs local; review aggregate outputs before sharing."),file.path(out_dir,"R5_PASS.txt"))
    else writeLines(c("R5 REVIEW",paste("Version:",version),paste("MI logged events:",nlog),"All requested fits and draws succeeded; inspect logged events before manuscript use.","Keep private outputs local; review aggregate outputs before sharing."),file.path(out_dir,"R5_REVIEW.txt"))
  }else writeLines("R5 SMOKE COMPLETE - NOT FOR PUBLICATION",file.path(out_dir,"R5_SMOKE_COMPLETE.txt"))
  print(perf_table,row.names=FALSE);print(paired,row.names=FALSE);msg("Report: ",outfile)
  invisible(outfile)
}

tryCatch(r5_main(),error=function(e){
  for(f in c("R5_PASS.txt","R5_REVIEW.txt","R5_COMPLETE.txt","R5_SMOKE_COMPLETE.txt")) {p<-file.path(out_dir,f);if(file.exists(p))unlink(p)}
  writeLines(c("R5 FAILED",paste("Mode:",run_mode),paste("Time:",Sys.time()),conditionMessage(e),
    "Do not use incomplete results. Preserve checkpoints; rerun unchanged to resume.","Inspect R5_FAILED.txt and any failed-draw CSV locally."),file.path(out_dir,"R5_FAILED.txt"))
  stop("R5 failed: ",conditionMessage(e),"\nSee R5_FAILED.txt in ",out_dir,call.=FALSE)
})
