# ============================================================================
# R6_MI_and_Nonlinearity.R
# COPD and documented hypercapnic acidosis: common 24-h landmark analysis
# Public reproducibility script | R6 public release v1
#
# Two separate sensitivity analyses for the earlier and later information
# models: outcome-inclusive development MI (linear ridge), and outcome-
# excluded MI with three-knot restricted cubic splines (RCS). No combined
# outcome-inclusive spline model; the primary R2 results remain unchanged.
#
# Outcome enters only MIMIC development MI as an auxiliary for the linear
# sensitivity fits, never as an imputed variable or model predictor. ALL
# prediction/evaluation completions exclude the outcome, including apparent
# development, bootstrap training/test, and external prediction. RCS uses
# seven continuous predictors (age, pH, PaCO2, HR, RR, SpO2, BUN); ordinal
# GCS and binary sex/IMV retain original coding. Knots are observed training
# sample p10/p50/p90, with the original deterministic rule for ties. Construct
# the nonlinear basis after raw-variable MI. Re-estimate knots in each
# internal training resample; never estimate knots from external patients.
#
# Requires formal R0 and R2 outputs from the same R environment, including
# the verified R2_engine.R, R2_primary_bundle.rds, and all four original R2
# Models/MICE_{MIMIC,eICU}_{M12_L24,M24_L24}_L24.rds files. R00/R0 handle
# either historical Excel or SQL-export input mode; R6 does not read Excel.
# Full-cohort prediction uses the stored R2 outcome-excluded completions.
# Full run: m=20, maxit=10, PMM donors=5, 10-fold CV ridge lambda.min,
# 200 patient-level internal / 500 hospital-cluster external bootstrap draws.
# Preserve R2 sampling, folds and seed schedule; no external recalibration.
#
# Run the entire script from the project root or set COPD_PROJECT_ROOT.
# COPD_R6_MODE=smoke reduces new-fit MI and bootstrap only (formal R2 required).
# Smoke output is separate; not for publication. COPD_R6_WORKERS=1 or 2
# (default 2). COPD_R6_RESTART_CHECKPOINTS=1 deliberately discards R6
# checkpoints in the selected output directory; default 0 resumes only with
# matching inputs/settings. Pre-public-release checkpoints are incompatible.
# Match R2's R and core package versions; no automatic package installation.
# Keep data_private, results_private, patient-level data, RDS and checkpoints
# local. Review disclosure permissions before sharing aggregate outputs.
# Public changes: paths, package checks, formal status, input-integrity and
# checkpoint release provenance. No statistical algorithm changes.
# ============================================================================
PROJECT_ROOT <- normalizePath(Sys.getenv("COPD_PROJECT_ROOT", unset="."),
                              winslash="/", mustWork=TRUE)
data_dir <- Sys.getenv("COPD_RESULTS_DIR", unset=file.path(PROJECT_ROOT,"results_private"))
r0_dir <- Sys.getenv("COPD_REVISION_R0_DIR", unset=file.path(data_dir,"R0_Data_QC"))
# Inherit the R2 output override unless explicitly selecting a reviewed archive.
r2_default <- Sys.getenv("COPD_REVISION_R2_DIR", unset="")
if(!nzchar(r2_default)) r2_default <- file.path(data_dir,"R2_Primary_Model")
r2_dir <- Sys.getenv("COPD_R6_R2_INPUT_DIR", unset=r2_default)
run_mode <- Sys.getenv("COPD_R6_MODE", unset="final") # final | smoke
restart_flag <- Sys.getenv("COPD_R6_RESTART_CHECKPOINTS", unset="0")
if(!restart_flag %in% c("0","1")) stop("COPD_R6_RESTART_CHECKPOINTS must be 0 or 1")
restart_checkpoints <- identical(restart_flag,"1")
if(!run_mode %in% c("final","smoke")) stop("COPD_R6_MODE must be final or smoke")
out_dir <- Sys.getenv("COPD_R6_OUTPUT_DIR", unset=file.path(data_dir,"R6_MI_and_Nonlinearity"))
if(run_mode=="smoke") out_dir <- paste0(out_dir,"_SMOKE_NOT_FOR_PUBLICATION")
# Never allow the output folder to be an input folder or its ancestor.
canon <- function(x) tolower(normalizePath(x,winslash="/",mustWork=FALSE))
if(any(vapply(c(r0_dir,r2_dir),function(x) {
  a <- canon(out_dir); b <- canon(x)
  identical(a,b)||startsWith(a,paste0(b,"/"))||startsWith(b,paste0(a,"/"))
},logical(1)))) stop("R6 output must be separate from R0/R2 input directories")
dir.create(out_dir,recursive=TRUE,showWarnings=FALSE)
if(!dir.exists(out_dir)) stop("Cannot create R6 output directory")
status_files <- c("R6_PASS.txt","R6_REVIEW.txt","R6_FAILED.txt","R6_COMPLETE.txt","R6_SMOKE_COMPLETE.txt")
for(f in status_files) { p <- file.path(out_dir,f); if(file.exists(p)&&unlink(p)!=0L) stop("Cannot clear stale marker: ",p) }

r6_main <- function() {
  version <- "R6_MI_NONLINEARITY_v1"
  public_release_revision <- "R6_PUBLIC_v1"
  start_time <- Sys.time()
  old_options <- options(repos=c(CRAN="https://cloud.r-project.org"),stringsAsFactors=FALSE,warn=1,
                         future.globals.maxSize=16*1024^3)
  old_rng <- RNGkind()
  on.exit({if(requireNamespace("future",quietly=TRUE)) future::plan(future::sequential)
    options(old_options);do.call(RNGkind,as.list(old_rng))},add=TRUE)
  packages <- c("dplyr","tidyr","mice","glmnet","pROC","PRROC","future","future.apply","openxlsx")
  missing_packages <- packages[!vapply(packages,requireNamespace,logical(1),quietly=TRUE)]
  if(length(missing_packages)) stop("Missing R packages: ",paste(missing_packages,collapse=", "),
    ". Install the documented versions used for R2; R6 never installs or upgrades packages.")
  msg <- function(...) cat(format(Sys.time(),"%H:%M:%S")," | ",...,"\n",sep="")
  cpdir <- file.path(out_dir,"Checkpoints"); tabdir <- file.path(out_dir,"Tables"); privdir <- file.path(out_dir,"Private")
  if(restart_checkpoints && dir.exists(cpdir)) unlink(cpdir,recursive=TRUE,force=TRUE)
  for(d in c(cpdir,tabdir,privdir)) dir.create(d,recursive=TRUE,showWarnings=FALSE)
  qc <- data.frame(check=character(),status=character(),detail=character())
  check <- function(label,ok,detail="") {
    pass <- isTRUE(ok)
    qc <<- rbind(qc,data.frame(check=label,status=if(pass)"PASS"else"FAIL",detail=as.character(detail)))
    if(!pass) {write.csv(qc,file.path(out_dir,"R6_QC_partial.csv"),row.names=FALSE,na="");stop(label,": ",detail,call.=FALSE)}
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
  input_files <- c(paths,bp,ep)
  check("R0/R2 inputs exist",all(file.exists(input_files)))
  input_hash <- as.character(tools::md5sum(input_files))
  check("Input MD5 values readable",length(input_hash)==4L&&!anyNA(input_hash)&&all(nchar(input_hash)==32L))
  r2 <- readRDS(bp); cfg <- r2$configuration
  check("R2 formal version/settings",identical(cfg$version,"R2_PRIMARY_REPRODUCTION_20261130_v1")&&
    identical(cfg$mode,"final")&&cfg$primary_landmark==24L&&identical(cfg$outcome_var,"death_28d_after_landmark")&&
    cfg$mice_m==20L&&cfg$mice_maxit==10L&&cfg$mice_donors==5L&&cfg$nfolds_final==10L&&cfg$nfolds_bootstrap==10L&&
    identical(cfg$lambda_choice,"lambda.min")&&cfg$seed_main==20260724L&&cfg$n_boot_internal==200L&&cfg$n_boot_external==500L&&
    isFALSE(cfg$mice_include_outcome_in_mimic)&&isFALSE(cfg$mice_include_outcome_in_eicu)&&isFALSE(cfg$primary_external_recalibration))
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
    all(pv[core]==cfg$run_signature$packages[core]),"Do not update R or analysis packages between R2 and R6")
  RNGkind("L'Ecuyer-CMRG",normal.kind="Inversion",sample.kind="Rejection")
  eng <- new.env(parent=globalenv());sys.source(ep,envir=eng)
  original <- cfg$model_specs; primary <- c("M12_L24","M24_L24"); outcome <- cfg$outcome_var; seed <- cfg$seed_main
  check("Engine locked original specifications",identical(eng$model_specs,original)&&identical(names(original),primary)&&
    identical(eng$outcome_var,outcome)&&eng$mice_m==20L&&eng$mice_maxit==10L&&eng$mice_donors==5L&&
    identical(eng$mice_continuous_method,"pmm")&&identical(eng$mice_binary_method,"logreg")&&identical(eng$lambda_choice,"lambda.min"))
  m <- if(run_mode=="final")20L else 2L; maxit <- if(run_mode=="final")10L else 2L
  ni <- if(run_mode=="final")200L else 3L; ne <- if(run_mode=="final")500L else 3L
  workers <- suppressWarnings(as.integer(Sys.getenv("COPD_R6_WORKERS",unset="2")))
  if(length(workers)!=1L||is.na(workers)||!workers%in%c(1L,2L))stop("COPD_R6_WORKERS must be 1 or 2")
  if(workers==2L) future::plan(future::multisession,workers=2L) else future::plan(future::sequential)
  source_fields <- unique(unlist(original,use.names=FALSE))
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
    # Keep only locked predictor inputs, endpoint and cluster.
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
  # Reuse the EXACT outcome-independent full-cohort completions from R2.
  # Verify against the saved mids objects and against the original R0 inputs.
  r2_par <- as.data.frame(r2$parameters)
  req(r2_par,c("model","development_imputation","feature","standardized_coefficient","center","scale","original_unit_coefficient","lambda"),"R2 parameters")
  check("R2 parameters complete",nrow(r2_par)==440L&&!anyDuplicated(r2_par[c("model","development_imputation","feature")]))
  refM <- r2$mimic_completed_by_model; refE <- r2$eicu_completed_by_model
  check("R2 completion names",identical(names(refM),primary)&&identical(names(refE),primary))
  mi_paths <- setNames(unlist(lapply(primary,function(nm)file.path(r2_dir,"Models",paste0("MICE_",c("MIMIC","eICU"),"_",nm,"_L24.rds")))),paste(rep(primary,each=2),rep(c("MIMIC","eICU"),2),sep="/"))
  check("Original R2 full MICE objects present",all(file.exists(mi_paths)))
  mids_hash <- as.character(tools::md5sum(mi_paths))
  check("Original R2 MICE MD5 values readable",length(mids_hash)==4L&&!anyNA(mids_hash)&&all(nchar(mids_hash)==32L))
  # Actual matrix/method checks, including on every new bootstrap imputation.
  validate_mi <- function(x,v,inclusive,context,expected_m) {
    z <- x$mids; pm <- z$predictorMatrix; meth <- z$method
    if(!identical(names(z$data),c(outcome,v))||!identical(rownames(pm),c(outcome,v))||!identical(colnames(pm),c(outcome,v))||
       !identical(names(meth),c(outcome,v))||any(pm[outcome,]!=0)||meth[[outcome]]!=""||any(diag(pm)!=0)||length(x$completed)!=expected_m)
      stop(context,": invalid actual imputation specification")
    active <- v[vapply(z$data[v],anyNA,logical(1))]
    if(length(active)&&any(meth[active]!="pmm"))stop(context,": missing predictor not assigned PMM")
    if(inclusive) {
      if(length(active)&&any(pm[active,outcome]!=1L)) stop(context,": outcome absent from an active development imputation model")
    } else if(any(pm[,outcome]!=0)) stop(context,": outcome entered a prediction imputation model")
    if(any(meth[setdiff(v,active)]!=""))stop(context,": complete predictor targeted for imputation")
    invisible(TRUE)
  }
  audit_matrix <- function(x,nm,stage) {
    pm <- x$mids$predictorMatrix
    data.frame(model=nm,stage=stage,target=rep(rownames(pm),times=ncol(pm)),auxiliary=rep(colnames(pm),each=nrow(pm)),used=as.integer(pm))
  }
  audit_methods <- function(x,nm,stage) {
    z<-x$mids; data.frame(model=nm,stage=stage,variable=names(z$method),method=unname(z$method),missing_before=vapply(z$data,function(w)sum(is.na(w)),integer(1)))
  }
  event_types <- function(x) {
    z <- x$mids$loggedEvents
    if(is.null(z)||!nrow(z))return(character())
    paste(as.character(z$dep),as.character(z$meth),as.character(z$out),sep=" | ")
  }
  count_events <- function(ev,nm,stage) {
    if(!length(ev))return(data.frame(model=nm,stage=stage,event="No logged events",count=0L))
    tt<-table(ev);data.frame(model=nm,stage=stage,event=names(tt),count=as.integer(tt))
  }
  base_audit <- list()
  for(nm in primary) {
    v <- original[[nm]]
    for(db in c("MIMIC","eICU")) {
      d<-if(db=="MIMIC")dm else de; completed<-if(db=="MIMIC")refM[[nm]]else refE[[nm]]
      obj<-readRDS(mi_paths[[paste(nm,db,sep="/")]])
      xx<-list(mids=obj,completed=completed)
      validate_mi(xx,v,FALSE,paste(nm,db,"locked R2"),20L)
      dd<-eng$prepare_mice_data(d,v,outcome,paste(nm,db))
      check(paste(nm,db,"R2 mids observed data aligned"),all(vapply(names(dd),function(k)same_num(nnum(dd[[k]]),nnum(obj$data[[k]])),logical(1))))
      eng$check_mi_completed(obj$data,obj,completed,v,outcome,FALSE,paste(nm,db,"locked R2"))
      check(paste(nm,db,"exact stored completed values"),all(vapply(seq_len(20L),function(j){
        z<-eng$complete_mice_as_numeric(obj,j,outcome);all(vapply(names(z),function(k)same_num(z[[k]],completed[[j]][[k]]),logical(1)))},logical(1))))
      base_audit[[paste(nm,db)]]<-list(matrix=audit_matrix(xx,nm,paste(db,"R2 prediction completions")),
        methods=audit_methods(xx,nm,paste(db,"R2 prediction completions")),events=count_events(event_types(xx),nm,paste(db,"R2 prediction completions")))
    }
    check(paste(nm,"R2 locked 400-probability predictions reproduced"),
      same_num(eng$predict_mi_model_set(r2$locked_mi_models[[nm]],refM[[nm]]),pM[,nm])&&
      same_num(eng$predict_mi_model_set(r2$locked_mi_models[[nm]],refE[[nm]]),pE[,nm]))
  }
  rm(r2,obj,xx,completed,dd);invisible(gc())

  msg("Step 2/6: prespecified sensitivity specifications, spline basis and paired resampling")
  # Seven continuous predictors receive 3-knot restricted cubic splines.
  # GCS is an ordinal score and remains linear; sex and IMV remain binary.
  # Each spline adds ONE nonlinear term to the existing linear term.
  # Knot locations are estimated from observed MIMIC training values only,
  # once per full training sample or bootstrap sample, shared by all MI fits.
  # R2 CV procedure otherwise unchanged (preprocessing within development sample,
  # not nested within CV folds, and repeated inside each outer bootstrap draw).
  continuous <- lapply(original,function(v)v[c(1,3,4,5,6,7,9)])
  knot_probs <- c(.10,.50,.90)
  get_knots <- function(d,v) {
    rows(lapply(v,function(k){
      x <- d[[k]][is.finite(d[[k]])];u <- sort(unique(x))
      if(length(u)<3L)stop("Fewer than three observed distinct training values: ",k)
      a <- unname(stats::quantile(x,knot_probs,type=7)); fallback<-FALSE
      # Predetermined tie rule, independent of outcome: choose quantiles of
      # distinct observed values if the usual sample quantiles coincide.
      if(any(diff(a)<=0)) {a<-unname(stats::quantile(u,knot_probs,type=1));fallback<-TRUE}
      if(any(diff(a)<=0)) {a<-u[c(1L,ceiling(length(u)/2),length(u))];fallback<-TRUE}
      if(any(!is.finite(a))||any(diff(a)<=0))stop("Invalid spline knots: ",k)
      data.frame(predictor=k,nonlinear_term=paste0(k,"__rcs"),k1=a[1],k2=a[2],k3=a[3],
        n_observed=length(x),n_unique=length(u),tie_fallback=fallback)
    }))
  }
  # Harrell-style 3-knot truncated-power basis normalized by (k3-k1)^2.
  # Use the algebraically equivalent explicit upper linear tail to avoid
  # cancellation when external observations exceed the training knot range.
  rcs3 <- function(x,k1,k2,k3) {
    r<-k3-k1;b<-k3-k2;a<-k2-k1
    if(!is.finite(r)||r<=0||b<=0||a<=0||any(!is.finite(x)))stop("Invalid RCS argument")
    ans<- (pmax(x-k1,0)^3-r/b*pmax(x-k2,0)^3+a/b*pmax(x-k3,0)^3)/r^2
    hi<-x>k3
    ans[hi]<-(r^3-r*b^2)/r^2+3*a/r*(x[hi]-k3)
    if(any(!is.finite(ans)))stop("Nonfinite RCS basis")
    ans
  }
  # Algebraic unit tests: value, continuity and affine tails, for fixed knots.
  check("RCS basis algebra and linear tails",same_num(rcs3(c(-2,0,1,2,3,4),0,1,2),c(0,0,.25,1.5,3,4.5))&&
    max(abs(diff(rcs3(c(2,3,4,5),0,1,2),differences=2)))<1e-12)
  transform_list <- function(ds,v,kn) {
    lapply(ds,function(d){
      z<-d[,c(outcome,v),drop=FALSE]
      for(j in seq_len(nrow(kn))) {
        z[[kn$nonlinear_term[j]]]<-rcs3(z[[kn$predictor[j]]],kn$k1[j],kn$k2[j],kn$k3[j])
      }
      stopifnot(identical(names(z),c(outcome,v,kn$nonlinear_term)))
      z
    })
  }
  out_names<-setNames(c("OutcomeMI12","OutcomeMI24"),primary)
  rcs_names<-setNames(c("Spline12","Spline24"),primary)
  new_names<-c(unname(out_names),unname(rcs_names))
  full_knots<-setNames(lapply(primary,function(nm)get_knots(dm,continuous[[nm]])),primary)
  all_specs<-c(original,setNames(original,unname(out_names)),setNames(lapply(primary,function(nm)c(original[[nm]],full_knots[[nm]]$nonlinear_term)),unname(rcs_names)))
  check("Four new models: 10 linear or 17 spline terms",identical(names(all_specs),c(primary,new_names))&&
    identical(as.integer(lengths(all_specs)),c(10L,10L,10L,10L,17L,17L))&&all(vapply(all_specs,function(v)!outcome%in%v&&!anyDuplicated(v),logical(1))))
  spec_rows <- rows(lapply(names(all_specs),function(nm){
    v<-all_specs[[nm]];data.frame(model=nm,term_order=seq_along(v),term=v,
      input_predictor=sub("__rcs$","",v),term_type=ifelse(grepl("__rcs$",v),"Nonlinear spline basis",ifelse(v%in%eng$binary_predictors,"Binary",ifelse(grepl("gcs",v),"Ordinal, linear","Linear"))),
      development_MI=if(nm%in%out_names)"Outcome included"else"Outcome excluded",prediction_MI="Outcome excluded")
  }))
  sig <- list(version=version,public_release_revision=public_release_revision,mode=run_mode,hash=input_hash,mids_hash=mids_hash,specs=all_specs,
    seed=seed,m=m,maxit=maxit,ni=ni,ne=ne,R=R.version.string,platform=R.version$platform,RNG=RNGkind(),packages=pv,
    continuous=continuous,knot_probs=knot_probs,knot_quantile_type=7L,knot_tie_rule="distinct values type1 then min/mid/max",
    definition="Separate linear outcome-inclusive-development and outcome-free RCS pairs; all performance evaluation uses outcome-free completions; shared MI and R2 seed replay")
  sigpath <- file.path(cpdir,"signature.rds");eng$recover_checkpoint(sigpath)
  if(file.exists(sigpath))check("Checkpoint signature unchanged",identical(readRDS(sigpath),sig),"Keep input files/settings unchanged; set COPD_R6_RESTART_CHECKPOINTS=1 only for a deliberate restart")else{
    check("No orphan checkpoints",!length(list.files(cpdir)));eng$save_checkpoint(sig,sigpath)
  }
  drawM <- lapply(seq_len(ni),function(i){set.seed(seed+100000L+i);sample(seq_along(yM),length(yM),replace=TRUE)})
  drawE <- lapply(seq_len(ne),function(i){set.seed(seed+400000L+i);sc<-sample(uc,length(uc),replace=TRUE);unlist(lapply(sc,function(cl)which(clusters==cl)),use.names=FALSE)})
  replay<-rbind(rows(lapply(seq_len(ni),function(i){ix<-drawM[[i]];prev<-mean(yM[ix]);ref<-i0[i,primary,"Observed_event_rate"]+mean(yM)
    data.frame(cohort="MIMIC-IV",iteration=i,n=length(ix),events=sum(yM[ix]),event_rate=prev,max_abs_difference=max(abs(ref-prev)))})),
    rows(lapply(seq_len(ne),function(i){ix<-drawE[[i]];prev<-mean(yE[ix]);ref<-e0[i,primary,"Observed_event_rate"]
    data.frame(cohort="eICU-CRD",iteration=i,n=length(ix),events=sum(yE[ix]),event_rate=prev,max_abs_difference=max(abs(ref-prev)))})))
  check("Every R2 replay event rate matches",nrow(replay)==ni+ne&&all(replay$max_abs_difference<1e-12))
  foldsM <- lapply(seq_len(ni),function(i)eng$make_grouped_stratified_foldid(yM[drawM[[i]]],drawM[[i]],k=10L,seed=seed+200000L+i))
  check("All bootstrap grouped CV folds valid",all(vapply(seq_len(ni),function(i){f<-foldsM[[i]];ix<-drawM[[i]];length(f)==length(ix)&&length(unique(f))==10L&&all(vapply(split(f,ix),function(x)length(unique(x))==1L,logical(1)))},logical(1))))
  # Preflight all bootstrap knot sets before expensive fitting; no outcome used.
  boot_knots<-setNames(lapply(primary,function(nm)lapply(drawM,function(ix)get_knots(dm[ix,,drop=FALSE],continuous[[nm]]))),primary)
  check("All development and bootstrap knot sets finite and ordered",all(vapply(c(full_knots,unlist(boot_knots,recursive=FALSE)),function(k)nrow(k)==7L&&all(is.finite(as.matrix(k[c("k1","k2","k3")])) )&&all(k$k1<k$k2&k$k2<k$k3),logical(1))))
  write.csv(replay,file.path(tabdir,"BOOTSTRAP_REPLAY.csv"),row.names=FALSE)

  msg("Step 3/6: two sensitivity models per cutoff; shared outcome-free prediction imputation")
  run_mi <- function(d,v,s,context,inclusive=FALSE) {
    x<-eng$run_mice_imputation(df=d,variables=v,outcome=outcome,dataset_name=context,m=m,maxit=maxit,
      seed=s,donors=5L,include_outcome_as_predictor=inclusive,print_flag=FALSE)
    validate_mi(x,v,inclusive,context,m);x
  }
  pars <- function(fit,nm,kn=NULL,check_data=NULL) {
    rows(lapply(seq_along(fit$fits),function(i){
      f<-fit$fits[[i]];co<-as.matrix(stats::coef(f$cvfit,s=f$selected_lambda));v<-f$predictors
      stopifnot(identical(rownames(co),c("(Intercept)",v)),all(is.finite(co)),all(f$scale>0),is.finite(f$selected_lambda),f$selected_lambda>0)
      br<-as.numeric(co[-1,1])/as.numeric(f$scale);ar<-co[1,1]-sum(br*f$center)
      if(!is.null(check_data)) {
        x<-eng$make_numeric_matrix(check_data,v,"parameter reconstruction")
        p<-eng$clip_prob(stats::plogis(ar+as.vector(x%*%br)))
        if(!same_num(p,eng$predict_ridge_complete(f,check_data),1e-8))stop(nm,": coefficient reconstruction failed")
      }
      data.frame(model=nm,development_imputation=i,feature=c("(Intercept)",v),standardized_coefficient=as.numeric(co[,1]),
        center=c(NA_real_,as.numeric(f$center)),scale=c(NA_real_,as.numeric(f$scale)),original_unit_coefficient=c(ar,br),
        lambda=f$selected_lambda,lambda_min=f$cvfit$lambda.min,lambda_1se=f$cvfit$lambda.1se,alpha=0,training_n=f$training_n,training_events=f$training_events)
    }))
  }
  verify_draws<-function(r,n,nm,stage) {
    good<-length(r)==n&&all(vapply(r,function(x)isTRUE(x$ok),logical(1)))
    if(!good){
      bad<-Filter(function(x)!isTRUE(x$ok),r)
      if(length(bad))write.csv(rows(lapply(bad,function(x)data.frame(cutoff=nm,stage=stage,iteration=x$iteration,error=x$error))),
        file.path(out_dir,paste0("R6_FAILED_DRAWS_",nm,"_",stage,".csv")),row.names=FALSE)
      stop(nm," ",stage,": not all draws successful. Rerun unchanged to retry failed draws.")
    }
    if(!identical(as.integer(vapply(r,function(x)x$iteration,numeric(1))),seq_len(n)))stop("Checkpoint iteration order mismatch")
  }
  # Keep this closure local per cutoff. Both alternatives share the same
  # outcome-free bootstrap completions and exactly the R2 sampling schedule.
  run_cutoff <- function(nm,j) {
    v<-original[[nm]];yn<-unname(out_names[[nm]]);sn<-unname(rcs_names[[nm]]);vn<-c(yn,sn)
    md<-dm[,c(outcome,v),drop=FALSE];ed<-de[,c(outcome,v),drop=FALSE]
    fm<-refM[[nm]][seq_len(m)];fe<-refE[[nm]][seq_len(m)]
    kn<-full_knots[[nm]];bk<-boot_knots[[nm]];sv<-c(v,kn$nonlinear_term)
    fm_s<-transform_list(fm,v,kn);fe_s<-transform_list(fe,v,kn)
    fp<-file.path(cpdir,paste0(nm,"_full.rds"));eng$recover_checkpoint(fp)
    if(file.exists(fp)) {
      full<-readRDS(fp);stopifnot(identical(full$signature,sig),identical(full$cutoff,nm),identical(full$knots,kn));msg(nm,": loaded full fits")
    } else {
      msg(nm,": full outcome-inclusive development MI and linear ridge; RCS fits on locked R2 completions")
      iy<-run_mi(md,v,seed+1000L+j,paste(nm,"full development inclusive"),TRUE)
      fy<-eng$fit_mi_model_set(iy$completed,v,outcome,fold,lambda_choice="lambda.min")
      fs<-eng$fit_mi_model_set(fm_s,sv,outcome,fold,lambda_choice="lambda.min")
      fits<-setNames(list(fy,fs),vn)
      pm<-setNames(list(eng$predict_mi_model_set(fy,fm),eng$predict_mi_model_set(fs,fm_s)),vn)
      pe<-setNames(list(eng$predict_mi_model_set(fy,fe),eng$predict_mi_model_set(fs,fe_s)),vn)
      full<-list(signature=sig,cutoff=nm,knots=kn,fits=fits,pM=pm,pE=pe,
        app=lapply(pm,function(p)metric_vec(yM,p)),ext=lapply(pe,function(p)metric_vec(yE,p)),
        parameters=rbind(pars(fy,yn,check_data=fe[[1]]),pars(fs,sn,check_data=fe_s[[1]])),
        mi_matrix=audit_matrix(iy,yn,"MIMIC full development inclusive"),mi_methods=audit_methods(iy,yn,"MIMIC full development inclusive"),
        mi_events=count_events(event_types(iy),yn,"MIMIC full development inclusive"))
      eng$save_checkpoint(full,fp);rm(iy,fy,fs,fits,pm,pe);invisible(gc())
    }
    stopifnot(identical(names(full$fits),vn),identical(full$fits[[yn]]$predictors,v),identical(full$fits[[sn]]$predictors,sv),
      all(vapply(full$fits,function(f)length(f$fits)==m,logical(1))),nrow(full$parameters)==m*(11L+18L))
    for(k in vn)stopifnot(same_num(metric_vec(yM,full$pM[[k]]),full$app[[k]]),same_num(metric_vec(yE,full$pE[[k]]),full$ext[[k]]))
    # For outcome-inclusive development, training-set performance is ALSO
    # evaluated on outcome-free completions; otherwise the observed outcome
    # could influence apparent/optimism-corrected prediction performance.
    # Spline fitting and both alternatives' evaluation use the same outcome-
    # excluded bootstrap completion. Test on original R2 outcome-free data.
    iw<-function(i)tryCatch({
      ix<-drawM[[i]];d<-md[ix,,drop=FALSE];yb<-yM[ix];s<-seed+300000L+i*10L+j
      im0<-run_mi(d,v,s,paste(nm,"internal",i,"prediction excluded"),FALSE)
      im1<-run_mi(d,v,s,paste(nm,"internal",i,"development included"),TRUE)
      fy<-eng$fit_mi_model_set(im1$completed,v,outcome,foldsM[[i]],lambda_choice="lambda.min")
      kt<-bk[[i]];zboot<-transform_list(im0$completed,v,kt);ztest<-transform_list(fm,v,kt)
      fs<-eng$fit_mi_model_set(zboot,sv,outcome,foldsM[[i]],lambda_choice="lambda.min")
      train<-rbind(metric_vec(yb,eng$predict_mi_model_set(fy,im0$completed)),metric_vec(yb,eng$predict_mi_model_set(fs,zboot)))
      test<-rbind(metric_vec(yM,eng$predict_mi_model_set(fy,fm)),metric_vec(yM,eng$predict_mi_model_set(fs,ztest)))
      rownames(train)<-rownames(test)<-vn
      list(ok=TRUE,iteration=i,train=train,test=test,events0=event_types(im0),events1=event_types(im1),
        inclusive_targets=sum(im1$mids$method!=""),outcome_auxiliary_targets=sum(im1$mids$method!=""&im1$mids$predictorMatrix[,outcome]==1L),
        outcome_free_nonzero=sum(im0$mids$predictorMatrix[,outcome]!=0L))
    },error=function(e)list(ok=FALSE,iteration=i,error=conditionMessage(e)))
    ew<-function(i)tryCatch({
      ix<-drawE[[i]];d<-ed[ix,,drop=FALSE];yb<-yE[ix]
      im0<-run_mi(d,v,seed+500000L+i*10L+j,paste(nm,"external",i,"prediction excluded"),FALSE)
      zs<-transform_list(im0$completed,v,kn)
      a<-rbind(metric_vec(yb,eng$predict_mi_model_set(full$fits[[yn]],im0$completed)),
        metric_vec(yb,eng$predict_mi_model_set(full$fits[[sn]],zs)));rownames(a)<-vn
      list(ok=TRUE,iteration=i,metric=a,events0=event_types(im0),outcome_free_nonzero=sum(im0$mids$predictorMatrix[,outcome]!=0L))
    },error=function(e)list(ok=FALSE,iteration=i,error=conditionMessage(e)))
    ir<-eng$run_checkpointed_batches(seq_len(ni),iw,file.path(cpdir,paste0(nm,"_internal.rds")),5L,workers>1L,paste(nm,"internal both sensitivities"))
    verify_draws(ir,ni,nm,"internal")
    er<-eng$run_checkpointed_batches(seq_len(ne),ew,file.path(cpdir,paste0(nm,"_external.rds")),5L,workers>1L,paste(nm,"external both sensitivities"))
    verify_draws(er,ne,nm,"external")
    mi_qc<-rbind(rows(lapply(ir,function(x)data.frame(cutoff=nm,stage="Internal",iteration=x$iteration,inclusive_targets=x$inclusive_targets,
      outcome_auxiliary_targets=x$outcome_auxiliary_targets,outcome_free_nonzero=x$outcome_free_nonzero,excluded_MI_events=length(x$events0),inclusive_MI_events=length(x$events1)))),
      rows(lapply(er,function(x)data.frame(cutoff=nm,stage="External",iteration=x$iteration,inclusive_targets=NA_integer_,outcome_auxiliary_targets=NA_integer_,
        outcome_free_nonzero=x$outcome_free_nonzero,excluded_MI_events=length(x$events0),inclusive_MI_events=NA_integer_))))
    stopifnot(all(mi_qc$outcome_free_nonzero==0L),all(mi_qc$inclusive_targets==mi_qc$outcome_auxiliary_targets,na.rm=TRUE))
    ans<-setNames(lapply(vn,function(k){
      train<-do.call(rbind,lapply(ir,function(x)x$train[k,metrics]));test<-do.call(rbind,lapply(ir,function(x)x$test[k,metrics]))
      ext<-do.call(rbind,lapply(er,function(x)x$metric[k,metrics]));opt<-train-test
      stopifnot(all(is.finite(opt)),all(is.finite(ext)),same_num(train[,"Observed_event_rate"],replay$event_rate[seq_len(ni)]),
        same_num(test[,"Observed_event_rate"],rep(mean(yM),ni)),same_num(ext[,"Observed_event_rate"],replay$event_rate[ni+seq_len(ne)]))
      list(app=full$app[[k]],corrected=full$app[[k]]-colMeans(opt),ext=full$ext[[k]],optimism=opt,external=ext,pM=full$pM[[k]],pE=full$pE[[k]])
    }),vn)
    events<-rbind(count_events(unlist(lapply(ir,function(x)x$events1),use.names=FALSE),yn,"Internal development inclusive"),
      count_events(unlist(lapply(ir,function(x)x$events0),use.names=FALSE),nm,"Internal shared outcome-free"),
      count_events(unlist(lapply(er,function(x)x$events0),use.names=FALSE),nm,"External shared outcome-free"))
    msg(nm,": both variants complete (",ni," internal / ",ne," external draws each)")
    list(results=ans,parameters=full$parameters,mi_matrix=full$mi_matrix,mi_methods=full$mi_methods,mi_events=full$mi_events,
      boot_events=events,boot_mi_qc=mi_qc,bootlog=data.frame(model=vn,internal_success=ni,external_success=ne,fits=m,probabilities_per_patient=m*m))
  }
  cuts<-setNames(vector("list",length(primary)),primary)
  for(j in seq_along(primary)) {
    nm<-primary[j];cuts[[nm]]<-run_cutoff(nm,j)
    check(paste(nm,"both variants complete and outcome policies verified"),all(cuts[[nm]]$bootlog$internal_success==ni)&&all(cuts[[nm]]$bootlog$external_success==ne)&&all(cuts[[nm]]$boot_mi_qc$outcome_free_nonzero==0L))
    write.csv(rows(lapply(Filter(Negate(is.null),cuts),function(x)x$bootlog)),file.path(tabdir,"MODEL_PROGRESS.csv"),row.names=FALSE)
    write.csv(qc,file.path(out_dir,"R6_QC_partial.csv"),row.names=FALSE);invisible(gc())
  }
  msg("Step 4/6: reconcile primary and sensitivity performance, paired differences and gain contrasts")
  variants<-c(cuts[[primary[1]]]$results,cuts[[primary[2]]]$results)
  variants<-variants[new_names]
  res<-c(setNames(lapply(primary,function(nm)list(app=app0[nm,metrics],corrected=corr0[nm,metrics],ext=ext0[nm,metrics],
    optimism=i0[seq_len(ni),nm,metrics,drop=FALSE][,1,],external=e0[seq_len(ne),nm,metrics,drop=FALSE][,1,],pM=pM[,nm],pE=pE[,nm])),primary),variants)
  check("Six model result names",identical(names(res),names(all_specs)))
  ci<-function(x)c(lower_95CI=eng$quantile_safe(x,.025),upper_95CI=eng$quantile_safe(x,.975))
  point<-function(nm,db,mt)if(db=="MIMIC-IV")unname(res[[nm]]$corrected[mt])else unname(res[[nm]]$ext[mt])
  ns<-c("MIMIC-IV"=length(yM),"eICU-CRD"=length(yE));es<-c("MIMIC-IV"=sum(yM),"eICU-CRD"=sum(yE))
  perf<-rows(lapply(names(res),function(nm)rows(lapply(names(ns),function(db)rows(lapply(metrics,function(mt){
    bounds<-if(db=="eICU-CRD")ci(if(nm%in%primary)e0[,nm,mt]else res[[nm]]$external[,mt])else c(NA_real_,NA_real_)
    data.frame(dataset=db,model=nm,metric=mt,n=unname(ns[db]),events=unname(es[db]),estimate=point(nm,db,mt),
      lower_95CI=unname(bounds[1]),upper_95CI=unname(bounds[2]),bootstrap_n=if(nm%in%primary)if(db=="MIMIC-IV")200L else 500L else if(db=="MIMIC-IV")ni else ne,
      validation=if(db=="MIMIC-IV")"Optimism-corrected point estimate"else"Hospital-cluster percentile CI; frozen MIMIC fits")
  }))))))
  keep<-perf[perf$model%in%primary,];ix<-match(paste(keep$dataset,keep$model,keep$metric),paste(r2_original_perf$dataset,r2_original_perf$model,r2_original_perf$metric))
  check("All R2 performance values and intervals retained",!anyNA(ix)&&same_num(keep$estimate,r2_original_perf$estimate[ix])&&
    same_num(keep$lower_95CI,r2_original_perf$lower_95CI[ix])&&same_num(keep$upper_95CI,r2_original_perf$upper_95CI[ix]))
  pairs<-data.frame(analysis=c("Primary_24_vs_12","OutcomeMI_24_vs_12","Spline_24_vs_12","OutcomeMI_vs_primary_12","OutcomeMI_vs_primary_24","Spline_vs_primary_12","Spline_vs_primary_24"),
    reference=c(primary[1],out_names[1],rcs_names[1],primary[1],primary[2],primary[1],primary[2]),
    comparison=c(primary[2],out_names[2],rcs_names[2],out_names[1],out_names[2],rcs_names[1],rcs_names[2]),
    role=c("Locked primary","Sensitivity 24 vs 12","Sensitivity 24 vs 12",rep("Same-cutoff sensitivity vs primary",4)),row.names=NULL)
  direction<-function(mt)if(mt=="Brier")-1 else 1
  metric_label<-c(AUC="Delta_AUC",AUPRC="Delta_AUPRC",Brier="Brier_reduction",Scaled_Brier="Delta_Scaled_Brier")
  paired<-rows(lapply(seq_len(nrow(pairs)),function(j)rows(lapply(names(ns),function(db)rows(lapply(mainmetrics,function(mt){
    a<-pairs$reference[j];b<-pairs$comparison[j];pt<-direction(mt)*(point(b,db,mt)-point(a,db,mt))
    if(db=="MIMIC-IV"&&run_mode=="final") {
      ap<-direction(mt)*(res[[b]]$app[mt]-res[[a]]$app[mt]);op<-direction(mt)*(res[[b]]$optimism[,mt]-res[[a]]$optimism[,mt]);stopifnot(abs(pt-(ap-mean(op)))<1e-10)
    }
    bounds<-if(db=="eICU-CRD")ci(direction(mt)*(if(a%in%primary&&b%in%primary)e0[,b,mt]-e0[,a,mt]else res[[b]]$external[,mt]-res[[a]]$external[,mt]))else c(NA_real_,NA_real_)
    data.frame(dataset=db,analysis=pairs$analysis[j],reference=a,comparison=b,metric=unname(metric_label[mt]),
      reference_estimate=point(a,db,mt),comparison_estimate=point(b,db,mt),estimate=pt,lower_95CI=unname(bounds[1]),upper_95CI=unname(bounds[2]),
      n=unname(ns[db]),events=unname(es[db]),role=pairs$role[j])
  }))))))
  for(db in names(ns)) {
    x<-paired[paired$dataset==db&paired$analysis=="Primary_24_vs_12",];rr<-r2_original_inc[r2_original_inc$dataset==db,];ix<-match(x$metric,rr$metric)
    check(paste(db,"R2 primary paired gains preserved"),nrow(rr)==4L&&!anyNA(ix)&&same_num(x$estimate,rr$estimate[ix])&&
      same_num(x$lower_95CI,rr$lower_95CI[ix])&&same_num(x$upper_95CI,rr$upper_95CI[ix]))
  }
  # Does the incremental 24h-vs-12h performance change under the alternative?
  # Positive means a larger 24h gain under the alternative; NOT equivalence test.
  gain<-rows(lapply(c("OutcomeMI","Spline"),function(strategy)rows(lapply(names(ns),function(db)rows(lapply(mainmetrics,function(mt){
    nm<-if(strategy=="OutcomeMI")unname(out_names)else unname(rcs_names)
    g0<-direction(mt)*(point(primary[2],db,mt)-point(primary[1],db,mt));g1<-direction(mt)*(point(nm[2],db,mt)-point(nm[1],db,mt))
    bounds<-if(db=="eICU-CRD")ci(direction(mt)*((res[[nm[2]]]$external[,mt]-res[[nm[1]]]$external[,mt])-(res[[primary[2]]]$external[,mt]-res[[primary[1]]]$external[,mt])))else c(NA_real_,NA_real_)
    data.frame(dataset=db,strategy=strategy,metric=unname(metric_label[mt]),primary_gain=g0,sensitivity_gain=g1,estimate=g1-g0,
      lower_95CI=unname(bounds[1]),upper_95CI=unname(bounds[2]),definition="Sensitivity 24-vs-12 gain minus primary 24-vs-12 gain")
  }))))))
  check("All performance and planned paired contrasts produced",nrow(perf)==108L&&nrow(paired)==56L&&nrow(gain)==16L&&all(is.finite(perf$estimate))&&all(is.finite(paired$estimate))&&all(is.finite(gain$estimate)))

  msg("Step 5/6: model parameter, coefficient and spline-shape audits")
  new_par<-rows(lapply(cuts,function(x)x$parameters))
  check("New parameter counts and completeness",nrow(new_par)==m*58L&&!anyDuplicated(new_par[c("model","development_imputation","feature")])&&
    all(is.finite(new_par$standardized_coefficient))&&all(is.finite(new_par$original_unit_coefficient))&&all(new_par$lambda>0))
  check("Only intended terms in each fit",all(vapply(new_names,function(nm){z<-new_par[new_par$model==nm,];
    all(vapply(split(z$feature,z$development_imputation),function(v)identical(as.character(v),c("(Intercept)",all_specs[[nm]])),logical(1)))&&length(unique(z$development_imputation))==m},logical(1))))
  par_all<-rbind(r2_par[,names(new_par),drop=FALSE],new_par)
  coef_summary<-rows(lapply(split(par_all,list(par_all$model,par_all$feature),drop=TRUE),function(z){
    data.frame(model=z$model[1],feature=z$feature[1],n_fits=nrow(z),mean_standardized=mean(z$standardized_coefficient),
      sd_standardized=sd(z$standardized_coefficient),min_standardized=min(z$standardized_coefficient),max_standardized=max(z$standardized_coefficient),
      mean_original_unit=mean(z$original_unit_coefficient),sd_original_unit=sd(z$original_unit_coefficient),
      mean_lambda=mean(z$lambda),min_lambda=min(z$lambda),max_lambda=max(z$lambda))
  }))
  coef_comparison<-rows(lapply(primary,function(nm){
    alt<-unname(out_names[[nm]]);a<-coef_summary[coef_summary$model==nm,];b<-coef_summary[coef_summary$model==alt,]
    ix<-match(a$feature,b$feature);stopifnot(!anyNA(ix),nrow(a)==11L,nrow(b)==11L);b<-b[ix,]
    data.frame(cutoff=nm,feature=a$feature,primary_mean_standardized=a$mean_standardized,outcome_MI_mean_standardized=b$mean_standardized,
      difference_standardized=b$mean_standardized-a$mean_standardized,primary_mean_original_unit=a$mean_original_unit,
      outcome_MI_mean_original_unit=b$mean_original_unit,difference_original_unit=b$mean_original_unit-a$mean_original_unit,
      primary_mean_lambda=a$mean_lambda,outcome_MI_mean_lambda=b$mean_lambda,
      note="Descriptive means across penalized fits; not Rubin-pooled coefficients or causal effects")
  }))
  check("Outcome-inclusive coefficient comparison complete",nrow(coef_comparison)==22L&&all(is.finite(coef_comparison$difference_original_unit)))
  # Full-fit spline definitions are sufficient to reconstruct basis terms.
  knot_table<-rows(lapply(primary,function(nm)data.frame(model=unname(rcs_names[[nm]]),full_knots[[nm]],quantile_definition="Observed MIMIC training values; p10,p50,p90, type 7; distinct-value fallback if ties")))
  knot_boot<-rows(lapply(primary,function(nm)rows(lapply(seq_len(ni),function(i)data.frame(model=unname(rcs_names[[nm]]),iteration=i,boot_knots[[nm]][[i]])))))
  knot_summary<-rows(lapply(split(knot_boot,list(knot_boot$model,knot_boot$predictor),drop=TRUE),function(z)data.frame(model=z$model[1],predictor=z$predictor[1],n_draws=nrow(z),fallback_draws=sum(z$tie_fallback),
    k1_min=min(z$k1),k1_median=median(z$k1),k1_max=max(z$k1),k2_min=min(z$k2),k2_median=median(z$k2),k2_max=max(z$k2),k3_min=min(z$k3),k3_median=median(z$k3),k3_max=max(z$k3))))
  # Visualizable descriptive function shapes on the log-odds scale. Center
  # each function at its middle knot, hold all other predictors fixed.
  # These are across-fit average log-odds contrasts, NOT the logit of the
  # ensemble probability, not marginal effects, and not inference intervals.
  curve_data<-rows(lapply(primary,function(nm){
    k<-full_knots[[nm]];smodel<-unname(rcs_names[[nm]])
    rows(lapply(seq_len(nrow(k)),function(j){
      f<-k$predictor[j];g<-k$nonlinear_term[j];x<-dm[[f]][is.finite(dm[[f]])];lims<-unname(stats::quantile(x,c(.01,.99),type=7));xx<-sort(unique(c(seq(lims[1],lims[2],length.out=51L),k$k1[j],k$k2[j],k$k3[j])))
      ref<-k$k2[j];h<-rcs3(xx,k$k1[j],ref,k$k3[j])-rcs3(ref,k$k1[j],ref,k$k3[j]);dx<-xx-ref
      lin<-par_all[par_all$model==nm&par_all$feature==f,"original_unit_coefficient"]
      a<-new_par[new_par$model==smodel&new_par$feature==f,];b<-new_par[new_par$model==smodel&new_par$feature==g,]
      ix<-match(a$development_imputation,b$development_imputation);stopifnot(!anyNA(ix),length(lin)==20L,nrow(a)==m)
      sp<-outer(dx,a$original_unit_coefficient)+outer(h,b$original_unit_coefficient[ix])
      pl<-outer(dx,lin)
      rbind(data.frame(cutoff=nm,model=nm,predictor=f,value=xx,reference_value=ref,mean_log_odds_contrast=rowMeans(pl),min_across_fits=apply(pl,1,min),max_across_fits=apply(pl,1,max)),
        data.frame(cutoff=nm,model=smodel,predictor=f,value=xx,reference_value=ref,mean_log_odds_contrast=rowMeans(sp),min_across_fits=apply(sp,1,min),max_across_fits=apply(sp,1,max)))
    }))
  }))
  check("All 14 linear/spline shape pairs present",length(unique(paste(curve_data$cutoff,curve_data$predictor)))==14L&&all(is.finite(curve_data$mean_log_odds_contrast))&&all(abs(curve_data$mean_log_odds_contrast[curve_data$value==curve_data$reference_value])<1e-12))
  mi_matrix<-rbind(rows(lapply(base_audit,function(x)x$matrix)),rows(lapply(cuts,function(x)x$mi_matrix)))
  mi_methods<-rbind(rows(lapply(base_audit,function(x)x$methods)),rows(lapply(cuts,function(x)x$mi_methods)))
  mi_events<-rbind(rows(lapply(base_audit,function(x)x$events)),rows(lapply(cuts,function(x)x$mi_events)))
  boot_events<-rows(lapply(cuts,function(x)x$boot_events));boot_mi_qc<-rows(lapply(cuts,function(x)x$boot_mi_qc))
  check("Actual full prediction MI matrices exclude outcome; outcome never targeted",all(mi_matrix$used[grepl("prediction completions",mi_matrix$stage)&mi_matrix$auxiliary==outcome]==0L)&&
    all(mi_matrix$used[mi_matrix$target==outcome]==0L)&&all(mi_methods$method[mi_methods$variable==outcome]==""))
  check("No outcome leakage in any bootstrap prediction MI",nrow(boot_mi_qc)==2L*(ni+ne)&&all(boot_mi_qc$outcome_free_nonzero==0L)&&
    all(boot_mi_qc$inclusive_targets==boot_mi_qc$outcome_auxiliary_targets,na.rm=TRUE))
  check("R0/R2 inputs and four MICE files unchanged during analysis",
    identical(as.character(tools::md5sum(input_files)),input_hash)&&
    identical(as.character(tools::md5sum(mi_paths)),mids_hash))
  nlog<-sum(mi_events$count)+sum(boot_events$count)
  qc<-rbind(qc,data.frame(check="MICE logged events review",status=if(nlog==0L)"PASS"else"REVIEW",detail=paste("Unique full/shared bootstrap MI logged events:",nlog,"; inspect MI_EVENTS and BOOT_MI_EVENTS. Logged events are not automatic fitting failures.")))
  # Distinct knot fallback is a declared algorithm, not a fitted-outcome choice.
  boot_qc<-rbind(data.frame(model=primary,internal_success=200L,external_success=500L,fits=20L,probabilities_per_patient=400L),rows(lapply(cuts,function(x)x$bootlog)))
  optimism_audit<-rows(lapply(names(res),function(nm)data.frame(model=nm,metric=metrics,apparent=as.numeric(res[[nm]]$app[metrics]),
    mean_optimism=as.numeric(res[[nm]]$app[metrics]-res[[nm]]$corrected[metrics]),corrected=as.numeric(res[[nm]]$corrected[metrics]))))
  fmt<-function(x,l,u,d=3L)if(is.finite(l)&&is.finite(u))sprintf(paste0("%.",d,"f (%.",d,"f to %.",d,"f)"),x,l,u)else sprintf(paste0("%.",d,"f"),x)
  wide_perf<-function(metric_set)rows(lapply(names(ns),function(db)rows(lapply(names(res),function(nm){
    z<-perf[perf$dataset==db&perf$model==nm,,drop=FALSE];o<-data.frame(dataset=db,model=nm,n=z$n[1],events=z$events[1]);for(mt in metric_set){a<-z[z$metric==mt,,drop=FALSE];stopifnot(nrow(a)==1L);o[[mt]]<-fmt(a$estimate,a$lower_95CI,a$upper_95CI)};o
  }))))
  perf_table<-wide_perf(mainmetrics);cal_table<-wide_perf(c("O_E_ratio","Calibration_intercept","Calibration_slope","Mean_predicted_risk"))
  cohort_table<-data.frame(dataset=names(ns),n=unname(ns),events=unname(es),mortality_pct=100*unname(es/ns))
  runtime<-data.frame(component=c("version","mode","R","platform","RNG","R0_MIMIC_MD5","R0_EICU_MD5","R2_bundle_MD5","R2_engine_MD5","m","maxit","internal_B","external_B","workers","elapsed_minutes",packages),
    value=c(version,run_mode,R.version.string,R.version$platform,paste(RNGkind(),collapse=" / "),input_hash,as.character(c(m,maxit,ni,ne,workers)),
      as.character(as.numeric(difftime(Sys.time(),start_time,units="mins"))),unname(pv)))
  runtime<-rbind(runtime,data.frame(component=c("public_release_revision",paste0("MICE_MD5_",names(mi_paths))),
    value=c(public_release_revision,mids_hash),stringsAsFactors=FALSE))
  notes<-data.frame(topic=c("Mode","Scope","Outcome-inclusive development","Prediction imputation","Apparent/internal optimism","Nonlinear terms","Spline knots","Knot tie rule","Spline basis","Spline prediction","CV","External validation","Paired differences","Gain contrasts","Coefficient comparison","Spline shapes","Uncertainty","Privacy"),
    detail=c(if(run_mode=="final")"Formal M20 / 200 / 500"else"SMOKE ONLY, NOT FOR PUBLICATION; new model fits and resampling reduced; locked R2 primary unchanged",
      "Two separate sensitivity pairs on the locked common 24-h landmark cohorts. No combined outcome-inclusive spline model, no performance-driven model selection.",
      "Include observed binary endpoint only as auxiliary in MIMIC-IV development MI for both information cutoffs. Outcome never imputed and never a ridge predictor. Check actual active imputation rows.",
      "For every performance evaluation use outcome-excluded completions, including MIMIC-IV apparent/boot train, original-cohort boot test, and eICU-CRD. Full-cohort prediction completions are exact R2 saved datasets; bootstrap MI replayed with the R2 seeds.",
      "Internal resamples repeat outcome-inclusive development MI for linear fits, outcome-excluded MI for evaluation and RCS fits, scaling, grouped CV and ridge. Optimism = train minus original-cohort test, with both prediction sets outcome-free. Original test imputations are fixed R2 completions, not an independent test cohort.",
      "Seven continuous variables (age, pH, PaCO2, HR, RR, SpO2, BUN) use three-knot restricted cubic splines (one linear + one nonlinear term each). Ordinal GCS and binary sex and IMV retain original coding. 17 ridge terms, no interactions.",
      "10th, 50th, 90th percentiles (type 7) of observed MIMIC training values only; common knots across imputation fits; recomputed inside each internal bootstrap from its observed training rows. Never estimated on eICU or original-cohort bootstrap test.",
      "If tied quantiles, use type-1 quantiles of distinct observed training values, then min/middle/max if still tied. All fallbacks recorded. No outcome-dependent knot tuning.",
      "For knots a<b<c: h(x)=[(x-a)_+^3-(c-a)/(c-b)*(x-b)_+^3+(b-a)/(c-b)*(x-c)_+^3]/(c-a)^2; use x and h(x); affine tails. Export knots and coefficients on original basis scale.",
      "Construct nonlinear terms after raw-predictor MI (not separately imputed); apply only frozen training knots, centers, scales and penalized coefficients to completed prediction datasets. Mean of all m*m probabilities.",
      "Same 10-fold deviance lambda.min ridge approach as R2; duplicate bootstrap patients assigned to the same fold. Preprocessing estimated on the development sample before CV, repeated in outer bootstrap.",
      "Freeze MIMIC models; no external recalibration, no outcome in external MI. Same 500 hospital-cluster draws; the two sensitivity fits at each cutoff share each outcome-free eICU imputation.",
      "Four metrics; positive difference favors comparison model; Brier expressed as reference minus comparison. Same R2 sampling seeds, ordering, folds and prediction-imputation seed schedule; per-draw event-rate audit.",
      "Sensitivity 24-vs-12 gain minus primary 24-vs-12 gain. Positive means larger late-information gain under sensitivity; not an equivalence test.",
      "Compare standardized and original-unit coefficient means across penalized fits for outcome-inclusive vs primary, not Rubin pooling. Standardization may differ; no causal interpretation.",
      "Mean within-fit conditional log-odds contrast centered at the middle knot, with min/max across fits for description. Not pooled prediction risk, not inferential bands or significance tests.",
      "Internal optimism-corrected point estimates only. External percentile intervals type 6 conditional on development fits, no multiplicity adjustment. Sensitivities do not replace the primary analysis.",
      "Share only aggregate RESULTS.xlsx; Private, Checkpoints and original R2 MICE objects contain patient-level data or fits."))
  report<-list(QC_CHECKS=qc,COHORTS=cohort_table,MODEL_SPECS=spec_rows,PERFORMANCE_TABLE=perf_table,PERFORMANCE_FULL=perf,
    CALIBRATION_TABLE=cal_table,PAIRED_DIFFERENCES=paired,GAIN_CONTRASTS=gain,COEFFICIENT_COMPARISON=coef_comparison,COEFFICIENT_SUMMARY=coef_summary,
    MODEL_PARAMETERS=par_all,SPLINE_KNOTS=knot_table,BOOT_KNOT_SUMMARY=knot_summary,SPLINE_SHAPES=curve_data,INTERNAL_OPTIMISM=optimism_audit,
    BOOTSTRAP_QC=boot_qc,BOOTSTRAP_REPLAY=replay,MI_MATRIX=mi_matrix,MI_METHODS=mi_methods,MI_EVENTS=mi_events,BOOT_MI_EVENTS=boot_events,
    BOOT_MI_QC=boot_mi_qc,RUNTIME=runtime,NOTES=notes)
  # Keep actual bootstrap knots as aggregate CSV too, to audit all resamples.
  write.csv(knot_boot,file.path(tabdir,"BOOT_KNOTS_ALL.csv"),row.names=FALSE,na="")
  private_bundle<-list(configuration=sig,model_specs=all_specs,full_knots=full_knots,cohort_keys=list(MIMIC=dm[c("subject_id","hadm_id","stay_id")],
    EICU=de[c("uniquepid","patienthealthsystemstayid","patientunitstayid","hospitalid")]),outcomes=list(MIMIC=yM,EICU=yE),results=res,
    performance=perf,paired=paired,gain_contrasts=gain,parameters=par_all,internal_indices=drawM,external_indices=drawE,foldid_full=fold,bootstrap_folds=foldsM)
  eng$save_checkpoint(private_bundle,file.path(privdir,"R6_sensitivity_bundle.rds"))
  for(nm in names(report))write.csv(report[[nm]],file.path(tabdir,paste0(nm,".csv")),row.names=FALSE,na="")
  wb<-openxlsx::createWorkbook();header<-openxlsx::createStyle(fgFill="#24415A",fontColour="#FFFFFF",textDecoration="bold",wrapText=TRUE)
  for(nm in names(report)) {
    d<-as.data.frame(report[[nm]],stringsAsFactors=FALSE);stopifnot(!anyDuplicated(names(d)),nchar(nm)<=31L)
    openxlsx::addWorksheet(wb,nm,gridLines=FALSE);openxlsx::writeData(wb,nm,d,headerStyle=header,withFilter=nrow(d)>0L,keepNA=FALSE)
    openxlsx::freezePane(wb,nm,firstRow=TRUE);openxlsx::setRowHeights(wb,nm,rows=1L,heights=30)
    widths<-vapply(seq_along(d),function(j)max(12,min(65,max(c(nchar(names(d)[j])+2,nchar(as.character(d[[j]]))+2),na.rm=TRUE))),numeric(1))
    openxlsx::setColWidths(wb,nm,cols=seq_along(widths),widths=widths)
  }
  outfile<-file.path(out_dir,if(run_mode=="final")"R6_RESULTS.xlsx"else"R6_SMOKE_RESULTS.xlsx")
  openxlsx::saveWorkbook(wb,outfile,overwrite=TRUE);stopifnot(file.exists(outfile),identical(openxlsx::getSheetNames(outfile),names(report)))
  writeLines(capture.output(sessionInfo()),file.path(out_dir,"R6_sessionInfo.txt"))
  msg("Step 6/6: completed, elapsed minutes ",round(as.numeric(difftime(Sys.time(),start_time,units="mins")),2))
  if(run_mode=="final") {
    writeLines(c("R6 COMPUTATION COMPLETE",paste("Version:",version),paste("Completed:",Sys.time()),"Keep Private and Checkpoints local."),file.path(out_dir,"R6_COMPLETE.txt"))
    if(nlog==0L)writeLines(c("R6 PASS",paste("Version:",version),paste("QC checks:",nrow(qc)),"All planned fits and draws succeeded; R2 primary values preserved.","PASS concerns computation/QC, not evidence of improvement.","Upload R6_RESULTS.xlsx only."),file.path(out_dir,"R6_PASS.txt"))
    else writeLines(c("R6 REVIEW",paste("Version:",version),paste("MI logged events:",nlog),"All planned fits and draws succeeded; inspect logged events before manuscript use.","Upload R6_RESULTS.xlsx only."),file.path(out_dir,"R6_REVIEW.txt"))
  }else writeLines("R6 SMOKE COMPLETE - NOT FOR PUBLICATION",file.path(out_dir,"R6_SMOKE_COMPLETE.txt"))
  print(perf_table,row.names=FALSE);print(paired,row.names=FALSE);print(gain,row.names=FALSE);msg("Report: ",outfile)
  invisible(outfile)
}
tryCatch(r6_main(),error=function(e){
  for(f in c("R6_PASS.txt","R6_REVIEW.txt","R6_COMPLETE.txt","R6_SMOKE_COMPLETE.txt")) {p<-file.path(out_dir,f);if(file.exists(p))unlink(p)}
  writeLines(c("R6 FAILED",paste("Mode:",run_mode),paste("Time:",Sys.time()),conditionMessage(e),
    "Do not use incomplete results. Preserve checkpoints; rerun unchanged to resume.","Upload R6_FAILED.txt and failed-draw CSV if present."),file.path(out_dir,"R6_FAILED.txt"))
  stop("R6 failed: ",conditionMessage(e),"\nSee R6_FAILED.txt in ",out_dir,call.=FALSE)
})
