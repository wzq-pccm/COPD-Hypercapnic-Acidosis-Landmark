# ============================================================================
# R7_Final_Supporting_Analyses.R
# COPD and documented hypercapnic acidosis: common 24-h landmark analysis
# Public reproducibility script | R7 public release v1
# Original revision: R7_FINAL_SUPPORTING_20261201_v1
# Source revision SHA-256: 048c9aff101d560e727352f7d481162fe79a191e1d1a624454fc58754141ad9b
#
# Supporting analyses (exploratory; no multiplicity adjustment):
# 1. Any-position AECOPD/ARF and database-specific primary diagnosis groups.
# 2. New paired blood gas (BG) between 12 and 24 h, versus no new paired BG.
# 3. External intercept-only apparent recalibration of pooled point risks.
# 4. Discharge ascertainment and exclusion of 22 unknown hospital statuses.
# 5. eICU entry-restricted IMV proxy; outcome-excluded MI repeated once,
#    using the original frozen MIMIC model fits (not a real-time validation).
# 6. Decision curve analysis (DCA): internal 200 full MI/ridge refits,
#    external 1000 fixed-risk hospital-cluster draws; thresholds 5%-30%.
#
# Subgroup/other fixed-risk CIs are conditional on the point predictions;
# B500 patient draws for MIMIC subgroup analyses (apparent, no optimism
# correction), B500 hospital draws for eICU. Recalibration refits only the
# intercept within each draw, evaluating in the same draw. These are not
# the primary R2 repeated-imputation external CIs. Retain original R2 risks.
# Original S7 point estimates are checked at reported precision; its historical
# CI RNG is unavailable. R7 uses its documented seeds/draws and adds scaled
# Brier. Do not mix legacy S7 CIs with R7 rerun CIs in tables/figures.
#
# Requires formal R0 and R2 outputs from the same R/core-package environment,
# including the verified R2_engine.R and R2_primary_bundle.rds. R00/R0 handle
# either historical workbooks or SQL exports. R7 does not read raw Excel and
# does not require R1 or R3-R6. Match R2's R and core package versions.
# Run from project root or set COPD_PROJECT_ROOT; no automatic package install.
# Formal mode only (COPD_R7_MODE=final); no reduced smoke analysis in R7.
# COPD_R7_WORKERS=1 or 2 (default 2). COPD_R7_RESTART_CHECKPOINTS=1 deliberately
# removes R7 checkpoints; default 0 resumes only with matching provenance.
# Reset this flag to 0 before resuming. Pre-public-release checkpoints cannot
# be reused. Do not run concurrent jobs into the same output directory.
# Keep data_private/results_private, patient-level predictions, RDS, and
# checkpoints local. Review aggregate outputs before public disclosure.
# Public changes: paths, package checks, formal status, input-integrity,
# checkpoint release provenance and reporting; no statistical changes.
# ============================================================================

PROJECT_ROOT <- normalizePath(Sys.getenv("COPD_PROJECT_ROOT", unset="."),
                              winslash="/", mustWork=TRUE)
data_dir <- Sys.getenv("COPD_RESULTS_DIR", unset=file.path(PROJECT_ROOT,"results_private"))
r0_dir <- Sys.getenv("COPD_REVISION_R0_DIR", unset=file.path(data_dir,"R0_Data_QC"))
# Inherit R2's public output override unless a reviewed archive is specified.
r2_default <- Sys.getenv("COPD_REVISION_R2_DIR", unset="")
if(!nzchar(r2_default)) r2_default <- file.path(data_dir,"R2_Primary_Model")
r2_dir <- Sys.getenv("COPD_R7_R2_INPUT_DIR", unset=r2_default)
run_mode <- Sys.getenv("COPD_R7_MODE", unset="final")
if(!identical(run_mode,"final")) stop("R7 supports formal analysis only: COPD_R7_MODE=final")
restart_flag <- Sys.getenv("COPD_R7_RESTART_CHECKPOINTS", unset="0")
if(!restart_flag %in% c("0","1")) stop("COPD_R7_RESTART_CHECKPOINTS must be 0 or 1")
restart_checkpoints <- identical(restart_flag,"1")
out_dir <- Sys.getenv("COPD_R7_OUTPUT_DIR", unset=file.path(data_dir,"R7_Final_Supporting_Analyses"))
# Never allow the output folder to be an input folder or its ancestor.
canon <- function(x) tolower(normalizePath(x,winslash="/",mustWork=FALSE))
if(any(vapply(c(r0_dir,r2_dir),function(x) {
  a <- canon(out_dir); b <- canon(x)
  identical(a,b)||startsWith(a,paste0(b,"/"))||startsWith(b,paste0(a,"/"))
},logical(1)))) stop("R7 output must be separate from R0/R2 input directories")
dir.create(out_dir,recursive=TRUE,showWarnings=FALSE)
if(!dir.exists(out_dir)) stop("Cannot create R7 output directory")
status_files <- c("R7_PASS.txt","R7_REVIEW.txt","R7_FAILED.txt","R7_COMPLETE.txt","R7_SMOKE_COMPLETE.txt")
for(f in status_files) { p <- file.path(out_dir,f); if(file.exists(p)&&unlink(p)!=0L) stop("Cannot clear stale marker: ",p) }

r7_main <- function() {
  version <- "R7_FINAL_SUPPORTING_20261201_v1"
  public_release_revision <- "R7_PUBLIC_v1"
  start_time <- Sys.time()
  old_options <- options(repos=c(CRAN="https://cloud.r-project.org"),stringsAsFactors=FALSE,warn=1,
                         future.globals.maxSize=16*1024^3)
  old_rng <- RNGkind()
  on.exit({if(requireNamespace("future",quietly=TRUE)) future::plan(future::sequential)
    options(old_options);do.call(RNGkind,as.list(old_rng))},add=TRUE)
  packages <- c("dplyr","tidyr","mice","glmnet","pROC","PRROC","future","future.apply","openxlsx")
  missing_packages <- packages[!vapply(packages,requireNamespace,logical(1),quietly=TRUE)]
  if(length(missing_packages)) stop("Missing R packages: ",paste(missing_packages,collapse=", "),
    ". Install the documented versions used for R2; R7 never installs or upgrades packages.")
  msg <- function(...) cat(format(Sys.time(),"%H:%M:%S")," | ",...,"\n",sep="")
  cpdir <- file.path(out_dir,"Checkpoints"); tabdir <- file.path(out_dir,"Tables"); privdir <- file.path(out_dir,"Private")
  if(restart_checkpoints && dir.exists(cpdir)) {
    if(unlink(cpdir,recursive=TRUE,force=TRUE)!=0L || dir.exists(cpdir))
      stop("Cannot remove R7 checkpoint directory: ",cpdir)
  }
  for(d in c(cpdir,tabdir,privdir)) {
    dir.create(d,recursive=TRUE,showWarnings=FALSE)
    if(!dir.exists(d)) stop("Cannot create R7 directory: ",d)
  }
  qc <- data.frame(check=character(),status=character(),detail=character())
  check <- function(label,ok,detail="") {
    pass <- isTRUE(ok)
    qc <<- rbind(qc,data.frame(check=label,status=if(pass)"PASS"else"FAIL",detail=as.character(detail)))
    if(!pass) {write.csv(qc,file.path(out_dir,"R7_QC_partial.csv"),row.names=FALSE,na="");stop(label,": ",detail,call.=FALSE)}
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
    all(pv[core]==cfg$run_signature$packages[core]),"Do not update R or analysis packages between R2 and R7")
  RNGkind("L'Ecuyer-CMRG",normal.kind="Inversion",sample.kind="Rejection")
  eng <- new.env(parent=globalenv());sys.source(ep,envir=eng)
  original <- cfg$model_specs; primary <- c("M12_L24","M24_L24"); outcome <- cfg$outcome_var; seed <- cfg$seed_main
  check("Engine locked original specifications",identical(eng$model_specs,original)&&identical(names(original),primary)&&
    identical(eng$outcome_var,outcome)&&eng$mice_m==20L&&eng$mice_maxit==10L&&eng$mice_donors==5L&&
    identical(eng$mice_continuous_method,"pmm")&&identical(eng$mice_binary_method,"logreg")&&identical(eng$lambda_choice,"lambda.min"))
  workers <- suppressWarnings(as.integer(Sys.getenv("COPD_R7_WORKERS",unset="2")))
  if(length(workers)!=1L||is.na(workers)||!workers%in%c(1L,2L)) stop("COPD_R7_WORKERS must be 1 or 2")
  ni <- 200L; ne <- 500L; ns <- 500L; ndca <- 1000L
  thresholds <- seq(0.05,0.30,by=0.01)
  selected_thresholds <- c(.05,.10,.15,.20,.25,.30)
  metrics <- c("AUC","AUPRC","Brier","Scaled_Brier","Calibration_intercept","Calibration_slope","Observed_event_rate","Mean_predicted_risk","O_E_ratio")
  mainmetrics <- metrics[1:4]
  delta_labels <- c(AUC="Delta_AUC",AUPRC="Delta_AUPRC",Brier="Brier_reduction",Scaled_Brier="Delta_Scaled_Brier")
  directions <- setNames(ifelse(mainmetrics=="Brier",-1,1),mainmetrics)
  allpred <- unique(unlist(original,use.names=FALSE))
  bgfield <- "new_paired_bg_available_12_24h"
  anyfield <- "c__explicit_aecopd_or_arf_any_flag"
  proxyfields <- paste0("e__imv_entryrestricted_status_proxy_",c("12h","24h"))
  get_num <- function(d,v) eng$safe_numeric(d[[v]])
  read_master <- function(db,pred,n,p,events,keys) {
    d <- readRDS(paths[[db]])
    check(paste(db,"R0 metadata"),is.data.frame(d)&&nrow(d)==n&&ncol(d)==p&&!anyDuplicated(names(d))&&
      identical(attr(d,"R0_version"),"R0_FINAL_SCHEMA_20261129_v1")&&identical(attr(d,"cohort"),db)&&
      identical(attr(d,"model_specs"),original)&&identical(attr(d,"outcome_var"),outcome))
    extras <- if(db=="MIMIC")c("c__explicit_aecopd_or_arf_seq1_flag","c__seq1_unique_valid_flag","hospital_expire_flag","dischtime","landmark_time","icu_outtime") else
      c("c__explicit_aecopd_or_arf_primary_any_flag","c__diagnosis_primary_n_nonblank_icd_rows",proxyfields,
        "hospitalid","hospitaldischargestatus","hospitaldischargeoffset","unitdischargeoffset","landmark_offset_min")
    needed <- unique(c(keys,allpred,outcome,"landmark_hour","hospital_mortality",bgfield,anyfield,extras))
    req(d,needed,db); req(pred,c(keys,"y_true","landmark_hour",if(db=="EICU")"hospitalid"),paste(db,"R2"))
    key <- function(z)do.call(paste,c(lapply(z[keys],as.character),sep="|"))
    check(paste(db,"exact R2 keys and order"),!anyNA(d[keys])&&!anyNA(pred[keys])&&!anyDuplicated(key(d))&&
      !anyDuplicated(key(pred))&&nrow(pred)==n&&identical(key(d),key(pred)))
    y <- get_num(d,outcome)
    check(paste(db,"locked common landmark and endpoint"),all(y%in%c(0,1))&&sum(y)==events&&same_num(y,pred$y_true)&&
      all(get_num(d,"landmark_hour")==24L)&&all(nnum(pred$landmark_hour)==24L))
    if(db=="EICU")check("eICU hospital alignment",!anyNA(d$hospitalid)&&same_num(d$hospitalid,pred$hospitalid)&&length(unique(nnum(d$hospitalid)))==172L)
    z <- d[,needed,drop=FALSE]
    for(v in c(allpred,outcome,bgfield,anyfield))z[[v]] <- get_num(z,v)
    z[[outcome]] <- as.integer(z[[outcome]])
    z
  }
  dm <- read_master("MIMIC",r2$mimic_predictions,1009L,723L,201L,c("subject_id","hadm_id","stay_id"))
  de <- read_master("EICU",r2$eicu_predictions,2112L,1147L,249L,c("uniquepid","patienthealthsystemstayid","patientunitstayid"))
  yM <- dm[[outcome]]; yE <- de[[outcome]]; cl <- as.character(de$hospitalid); uc <- unique(cl)
  expected_missing <- list(MIMIC=c(0,0,0,0,4,3,7,6,35,0,0,0,0,0,3,3,4,3,3,0),
    EICU=c(0,0,0,0,32,231,44,660,243,0,0,0,0,0,26,215,38,570,58,0))
  for(db in c("MIMIC","EICU")) {
    d <- if(db=="MIMIC")dm else de
    check(paste(db,"original predictor missingness"),same_num(vapply(unlist(original,use.names=FALSE),function(v)sum(!is.finite(d[[v]])),numeric(1)),expected_missing[[db]]))
    check(paste(db,"original binary predictors"),all(vapply(d[eng$binary_predictors],function(x)all(x%in%c(0,1)),logical(1))))
  }
  pM <- cbind(M12_L24=r2$mimic_predictions$pred_M12_L24_apparent,M24_L24=r2$mimic_predictions$pred_M24_L24_apparent)
  pE <- cbind(M12_L24=r2$eicu_predictions$pred_M12_L24,M24_L24=r2$eicu_predictions$pred_M24_L24)
  check("Locked probability validity",all(is.finite(pM))&&all(is.finite(pE))&&all(pM>0&pM<1)&&all(pE>0&pE<1))
  metric_matrix <- function(y,p,mets=metrics) {
    if(length(y)!=nrow(p)||length(unique(y))!=2L||any(!is.finite(p))||any(p<=0|p>=1)) stop("Invalid evaluation sample")
    a <- t(vapply(seq_len(ncol(p)),function(j)eng$calc_metrics(y,p[,j])[mets],numeric(length(mets))))
    dimnames(a) <- list(colnames(p),mets)
    if(any(!is.finite(a)))stop("Nonfinite metric")
    a
  }
  app0 <- r2$apparent_metric_matrix[primary,metrics,drop=FALSE]
  ext0 <- r2$external_point_metric_matrix[primary,metrics,drop=FALSE]
  corr0 <- r2$corrected_metric_matrix[primary,metrics,drop=FALSE]
  i0 <- r2$metric_optimism_array[,primary,metrics,drop=FALSE]
  e0 <- r2$external_metric_array[,primary,metrics,drop=FALSE]
  check("Locked R2 point metric replay",same_num(metric_matrix(yM,pM),app0)&&same_num(metric_matrix(yE,pE),ext0))
  check("Locked R2 optimism and external arrays",identical(dim(i0),c(200L,2L,9L))&&identical(dim(e0),c(500L,2L,9L))&&
    all(is.finite(i0))&&all(is.finite(e0))&&same_num(app0-apply(i0,c(2,3),mean),corr0))
  check("Locked R2 full CV vector",identical(as.integer(r2$foldid_full),eng$make_stratified_foldid(yM,k=10L,seed=seed+3000L)))
  primary_perf <- r2$primary_performance; primary_inc <- r2$primary_incremental
  check("Locked R2 publication table structure",nrow(primary_perf)==36L&&nrow(primary_inc)==8L&&
    all(c("dataset","model","metric","estimate","lower_95CI","upper_95CI")%in%names(primary_perf)))
  # Check stored completions against observed original inputs before DCA replay.
  locked <- r2$locked_mi_models; completedM <- r2$mimic_completed_by_model; completedE <- r2$eicu_completed_by_model
  for(nm in primary) {
    for(db in c("MIMIC","EICU")) {
      d <- if(db=="MIMIC")dm else de
      a <- if(db=="MIMIC")completedM[[nm]] else completedE[[nm]]
      check(paste(db,nm,"20 complete prediction data sets"),length(a)==20L&&all(vapply(a,function(z){
        nrow(z)==nrow(d)&&all(c(outcome,original[[nm]])%in%names(z))&&all(vapply(c(outcome,original[[nm]]),function(v){
          x<-get_num(d,v);keep<-is.finite(x);w<-get_num(z,v);all(is.finite(w))&&same_num(w[keep],x[keep])},logical(1)))},logical(1))))
      pred <- if(db=="MIMIC")pM[,nm]else pE[,nm]
      check(paste(db,nm,"400-probability frozen prediction replay"),length(locked[[nm]]$fits)==20L&&
        identical(locked[[nm]]$predictors,original[[nm]])&&same_num(eng$predict_mi_model_set(locked[[nm]],a),pred,1e-9))
    }
  }
  rm(completedE,r2);invisible(gc())
  # All checkpoint files are tied to exact inputs, engine, settings and software.
  signature <- list(version=version,public_release_revision=public_release_revision,mode=run_mode,
    input_hash=input_hash,R_version=R.version.string,platform=R.version$platform,RNG=RNGkind(),
    collate=Sys.getlocale("LC_COLLATE"),packages=pv,seed=seed,
    original=original,ni=ni,ne=ne,ns=ns,ndca=ndca,thresholds=thresholds,
    fixed_seed=seed+700000L,original_external_DCA_seed=20261018L,
    proxy="eICU entry-restricted IMV, once-reimputed, frozen fits",recal="intercept refit in each cluster draw")
  sp <- file.path(cpdir,"signature.rds");eng$recover_checkpoint(sp)
  if(file.exists(sp))check("Checkpoint signature",identical(readRDS(sp),signature),"Changed inputs/settings: set COPD_R7_RESTART_CHECKPOINTS=1 only for a deliberate restart") else {
    check("No unidentified checkpoint",!length(list.files(cpdir,pattern="[.]rds$")));eng$save_checkpoint(signature,sp)
  }
  provenance <- data.frame(input=c("MIMIC_master.rds","EICU_master.rds","R2_primary_bundle.rds","R2_engine.R"),md5=input_hash)
  # Reuse original R2 external hospital draws. MIMIC subgroups use NEW B500
  # patient draws of fixed apparent predictions, not B200 full refits.
  drawM <- lapply(seq_len(ni),function(i){set.seed(seed+100000L+i);sample(seq_along(yM),length(yM),replace=TRUE)})
  drawE <- lapply(seq_len(ne),function(i){set.seed(seed+400000L+i);cs<-sample(uc,length(uc),replace=TRUE);unlist(lapply(cs,function(k)which(cl==k)),use.names=FALSE)})
  drawMS <- lapply(seq_len(ns),function(i){set.seed(seed+700000L+i);sample(seq_along(yM),length(yM),replace=TRUE)})
  replay <- rbind(rows(lapply(seq_len(ni),function(i){ix<-drawM[[i]];a<-mean(yM[ix]);b<-i0[i,primary,"Observed_event_rate"]+mean(yM);data.frame(dataset="MIMIC-IV",iteration=i,n=length(ix),events=sum(yM[ix]),event_rate=a,max_abs_difference=max(abs(b-a)))})),
    rows(lapply(seq_len(ne),function(i){ix<-drawE[[i]];a<-mean(yE[ix]);b<-e0[i,primary,"Observed_event_rate"];data.frame(dataset="eICU-CRD",iteration=i,n=length(ix),events=sum(yE[ix]),event_rate=a,max_abs_difference=max(abs(b-a)))})))
  check("All 700 R2 draw event rates reproduced",nrow(replay)==ni+ne&&all(replay$max_abs_difference<1e-12))
  foldsM <- lapply(seq_len(ni),function(i)eng$make_grouped_stratified_foldid(yM[drawM[[i]]],drawM[[i]],k=10L,seed=seed+200000L+i))
  check("Grouped internal CV folds",all(vapply(seq_len(ni),function(i){f<-foldsM[[i]];ix<-drawM[[i]];length(unique(f))==10L&&all(vapply(split(f,ix),function(z)length(unique(z))==1L,logical(1)))},logical(1))))
  write.csv(replay,file.path(tabdir,"BOOTSTRAP_REPLAY.csv"),row.names=FALSE)
  # A fixed-prediction bootstrap is CONDITIONAL on fitted models and completed
  # point risks. It is deliberately distinct from R2's reimputed external CI.
  all_boot_audit <- list(); review_notes <- character()
  bounds <- function(x,requested,tag) {
    keep <- is.finite(x); k <- sum(keep)
    if(k<ceiling(.95*requested))stop(tag,": fewer than 95% valid bootstrap draws")
    c(lower_95CI=as.numeric(quantile(x[keep],.025,names=FALSE,type=7)),upper_95CI=as.numeric(quantile(x[keep],.975,names=FALSE,type=7)))
  }
  fixed_eval <- function(y,p,draws,mask,tag,mets=mainmetrics,transform=NULL) {
    stopifnot(is.logical(mask),length(mask)==length(y),!anyNA(mask),sum(mask)>0L)
    # transform (if provided) is refit WITHIN each draw, and evaluated in it.
    eval <- function(ix) {
      py <- y[ix]; pp <- p[ix,,drop=FALSE]
      if(!is.null(transform))pp <- transform(py,pp)$p
      metric_matrix(py,pp,mets)
    }
    point <- eval(which(mask)); arr <- array(NA_real_,c(length(draws),ncol(p),length(mets)),dimnames=list(NULL,colnames(p),mets))
    errs <- character(length(draws))
    for(i in seq_along(draws)) {
      ix <- draws[[i]];ix <- ix[mask[ix]]
      a <- tryCatch(eval(ix),error=function(e){errs[i]<<-conditionMessage(e);NULL})
      if(!is.null(a))arr[i,,] <- a
    }
    good <- apply(is.finite(arr),1,all); k <- sum(good)
    all_boot_audit[[length(all_boot_audit)+1L]] <<- data.frame(analysis=tag,requested=length(draws),successful=k,failed=length(draws)-k,
      note=if(k==length(draws))"All draws valid"else paste(unique(errs[nzchar(errs)]),collapse=" | "))
    if(k<ceiling(.95*length(draws)))stop(tag,": fewer than 95% successful draws")
    if(k<length(draws))review_notes <<- c(review_notes,paste(tag,":",length(draws)-k,"invalid draws; percentile CI uses valid draws"))
    list(point=point,boot=arr,n=sum(mask),events=sum(y[mask]),B=length(draws),good=good)
  }
  summarize_perf <- function(a,db,analysis,group,validation) {
    rows(lapply(rownames(a$point),function(nm)rows(lapply(colnames(a$point),function(mt){
      ci<-bounds(a$boot[,nm,mt],a$B,paste(analysis,group,nm,mt));data.frame(dataset=db,analysis=analysis,subgroup=group,model=nm,metric=mt,
        n=a$n,events=a$events,estimate=a$point[nm,mt],lower_95CI=ci[1],upper_95CI=ci[2],valid_draws=sum(a$good),validation=validation)
    }))))
  }
  get_gain <- function(a,mt) list(point=unname(directions[mt]*(a$point[primary[2],mt]-a$point[primary[1],mt])),
    draws=unname(directions[mt]*(a$boot[,primary[2],mt]-a$boot[,primary[1],mt])))
  summarize_gain <- function(a,db,analysis,group,validation) rows(lapply(mainmetrics,function(mt){
    g<-get_gain(a,mt);ci<-bounds(g$draws,a$B,paste(analysis,group,mt));data.frame(dataset=db,analysis=analysis,subgroup=group,metric=unname(delta_labels[mt]),
      n=a$n,events=a$events,estimate=g$point,lower_95CI=ci[1],upper_95CI=ci[2],valid_draws=sum(is.finite(g$draws)),validation=validation)
  }))
  compare_gain <- function(a,b,db,analysis,ref,comp,validation) rows(lapply(mainmetrics,function(mt){
    x<-get_gain(a,mt);z<-get_gain(b,mt);diff<-z$draws-x$draws;ci<-bounds(diff,a$B,paste(analysis,ref,comp,mt));
    data.frame(dataset=db,analysis=analysis,reference=ref,comparison=comp,metric=unname(delta_labels[mt]),estimate=z$point-x$point,
      lower_95CI=ci[1],upper_95CI=ci[2],valid_draws=sum(is.finite(diff)),validation=validation)
  }))
  compare_absolute <- function(a,b,db,analysis,ref,comp,validation) rows(lapply(primary,function(nm)rows(lapply(mainmetrics,function(mt){
    diff<-directions[mt]*(b$boot[,nm,mt]-a$boot[,nm,mt]);ci<-bounds(diff,a$B,paste(analysis,nm,mt));
    data.frame(dataset=db,analysis=analysis,reference=ref,comparison=comp,model=nm,metric=unname(delta_labels[mt]),
      estimate=unname(directions[mt]*(b$point[nm,mt]-a$point[nm,mt])),lower_95CI=ci[1],upper_95CI=ci[2],valid_draws=sum(is.finite(diff)),validation=validation)
  }))))
  vm <- "Apparent MIMIC development risks; fixed predictions; patient bootstrap B500; NOT optimism-corrected"
  ve <- "Frozen MIMIC fits; fixed eICU risks; hospital-cluster bootstrap B500; conditional CI"
  msg("Step 2/6: diagnosis and new-paired-blood-gas subgroups")
  group_perf<-group_gain<-group_counts<-group_contrasts<-list()
  for(db in c("MIMIC-IV","eICU-CRD")) {
    isM<-db=="MIMIC-IV"; d<-if(isM)dm else de;y<-if(isM)yM else yE;p<-if(isM)pM else pE;dd<-if(isM)drawMS else drawE;val<-if(isM)vm else ve
    bg <- get_num(d,bgfield); anydx<-get_num(d,anyfield)
    pd <- get_num(d,if(isM)"c__explicit_aecopd_or_arf_seq1_flag"else"c__explicit_aecopd_or_arf_primary_any_flag")
    known <- if(isM)get_num(d,"c__seq1_unique_valid_flag")==1 else get_num(d,"c__diagnosis_primary_n_nonblank_icd_rows")>0
    check(paste(db,"diagnosis and BG source counts"),all(bg%in%c(0,1))&&all(anydx%in%c(0,1))&&!anyNA(known)&&
      sum(bg==1)==(if(isM)615L else 943L))
    check(paste(db,"diagnosis subgroup N and events"),sum(anydx==1)==(if(isM)580L else 1628L))
    check(paste(db,"diagnosis enriched events"),sum(y[anydx==1])==(if(isM)146L else 206L))
    check(paste(db,"primary diagnosis coverage"),sum(known)==(if(isM)1009L else 1622L))
    check(paste(db,"primary diagnosis flags"),all(pd[known]%in%c(0,1))&&sum(pd==1,na.rm=TRUE)==(if(isM)117L else 920L))
    check(paste(db,"primary diagnosis events"),sum(y[which(known&pd==1)])==(if(isM)24L else 89L))
    check(paste(db,"new BG events"),sum(y[bg==1])==(if(isM)159L else 138L))
    groups <- list(No_new_BG=bg==0,New_BG=bg==1,Other_diagnosis=anydx==0,Any_AECOPD_ARF=anydx==1,
      Other_known_primary=known & !is.na(pd) & pd==0,Primary_AECOPD_ARF=known & !is.na(pd) & pd==1)
    types <- c(No_new_BG="New_BG_S7",New_BG="New_BG_S7",Other_diagnosis="Diagnosis_any_position",Any_AECOPD_ARF="Diagnosis_any_position",
      Other_known_primary="Diagnosis_primary",Primary_AECOPD_ARF="Diagnosis_primary")
    check(paste(db,"subgroup masks"),all(vapply(groups,function(x)!anyNA(x)&&sum(x)>0L,logical(1)))&&
      all(groups$No_new_BG+groups$New_BG==1)&&all(groups$Other_diagnosis+groups$Any_AECOPD_ARF==1)&&
      identical(as.logical(groups$Other_known_primary|groups$Primary_AECOPD_ARF),as.logical(known)))
    rrlist <- list()
    for(g in names(groups)) {
      mask<-groups[[g]];a<-fixed_eval(y,p,dd,mask,paste(db,g));rrlist[[g]]<-a
      group_counts[[length(group_counts)+1L]]<-data.frame(dataset=db,analysis=unname(types[g]),subgroup=g,n=sum(mask),events=sum(y[mask]),mortality=sum(y[mask])/sum(mask),cohort_n=length(y),hospitals=if(isM)NA_integer_ else length(unique(cl[mask])))
      group_perf[[length(group_perf)+1L]]<-summarize_perf(a,db,unname(types[g]),g,val)
      group_gain[[length(group_gain)+1L]]<-summarize_gain(a,db,unname(types[g]),g,val)
    }
    group_counts[[length(group_counts)+1L]]<-data.frame(dataset=db,analysis="Diagnosis_primary",subgroup="No_usable_primary_ICD",n=sum(!known),events=sum(y[!known]),mortality=if(any(!known))mean(y[!known])else NA_real_,cohort_n=length(y),hospitals=if(isM)NA_integer_ else length(unique(cl[!known])))
    for(pair in list(c("No_new_BG","New_BG"),c("Other_diagnosis","Any_AECOPD_ARF"),c("Other_known_primary","Primary_AECOPD_ARF")))
      group_contrasts[[length(group_contrasts)+1L]]<-compare_gain(rrlist[[pair[1]]],rrlist[[pair[2]]],db,unname(types[pair[1]]),pair[1],pair[2],val)
  }
  group_counts<-rows(group_counts);group_perf<-rows(group_perf);group_gain<-rows(group_gain);group_contrasts<-rows(group_contrasts)
  check("All subgroup results produced",nrow(group_counts)==14L&&nrow(group_perf)==96L&&nrow(group_gain)==48L&&nrow(group_contrasts)==24L)
  # S7 historical comparison: exact source values from original Supplementary Table S7.
  # CI resampling seed is not available in the supplied S7 materials; compare
  # reported point estimates, DO NOT demand identical historical CI endpoints.
  hist <- data.frame(dataset=rep(c("MIMIC-IV","eICU-CRD"),each=2),subgroup=rep(c("No_new_BG","New_BG"),2),
    a12=c(.829,.797,.706,.740),a24=c(.864,.834,.742,.781),p12=c(.450,.593,.218,.361),p24=c(.481,.642,.264,.444),
    b12=c(.077,.151,.084,.110),b24=c(.074,.140,.080,.103),da=c(.0355,.0369,.0356,.0404),dp=c(.0311,.0494,.0463,.0826),db=c(.0026,.0105,.0043,.0069))
  historical <- rows(lapply(seq_len(nrow(hist)),function(i){
    h<-hist[i,];g<-group_perf[group_perf$analysis=="New_BG_S7"&group_perf$dataset==h$dataset&group_perf$subgroup==h$subgroup,];
    a<-group_gain[group_gain$analysis=="New_BG_S7"&group_gain$dataset==h$dataset&group_gain$subgroup==h$subgroup,]
    field<-c("a12","a24","p12","p24","b12","b24","da","dp","db"); orig<-as.numeric(unlist(h[field],use.names=FALSE))
    mt<-rep(c("AUC","AUPRC","Brier"),each=2); nm<-rep(primary,3)
    now<-c(vapply(seq_along(mt),function(j)g$estimate[g$model==nm[j]&g$metric==mt[j]],numeric(1)),vapply(unname(delta_labels[mainmetrics[1:3]]),function(k)a$estimate[a$metric==k],numeric(1)))
    dig<-c(rep(3L,6),rep(4L,3));data.frame(dataset=h$dataset,subgroup=h$subgroup,metric=c(paste(nm,mt),unname(delta_labels[mainmetrics[1:3]])),historical=orig,R7_estimate=now,reported_digits=dig,
      rounding_match=mapply(round,now,dig,USE.NAMES=FALSE)==orig,absolute_difference=abs(now-orig))
  }))
  # Original S7 also reports between-subgroup contrasts (new minus no new).
  h_between <- data.frame(dataset=rep(c("MIMIC-IV","eICU-CRD"),each=3L),metric=rep(unname(delta_labels[mainmetrics[1:3]]),2L),historical=c(.0014,.0183,.0079,.0048,.0363,.0026))
  h_now <- group_contrasts[group_contrasts$analysis=="New_BG_S7",,drop=FALSE]
  idx <- match(paste(h_between$dataset,h_between$metric),paste(h_now$dataset,h_now$metric))
  check("S7 historical between-subgroup match keys",!anyNA(idx))
  z <- h_now$estimate[idx]
  historical <- rbind(historical,data.frame(dataset=h_between$dataset,subgroup="New_minus_no_new_BG",metric=h_between$metric,historical=h_between$historical,R7_estimate=z,reported_digits=4L,rounding_match=round(z,4)==h_between$historical,absolute_difference=abs(z-h_between$historical)))
  if(any(!historical$rounding_match))review_notes<-c(review_notes,"Some original S7 rounded point estimates differ; inspect S7_HISTORICAL. New CIs intentionally use documented R7 draws.")
  for(nm in c("group_counts","group_perf","group_gain","group_contrasts","historical"))write.csv(get(nm),file.path(tabdir,paste0(toupper(nm),".csv")),row.names=FALSE,na="")

  msg("Step 3/6: external intercept-only recalibration (supplementary)")
  # Fit an intercept shift to the POOLED probabilities, not to individual MI
  # model coefficients. All slopes fixed at 1 in the update equation.
  recalibrate <- function(y,p) {
    if(length(unique(y))!=2L)stop("Recalibration requires events and nonevents")
    z <- p; alpha <- setNames(numeric(ncol(p)),colnames(p))
    for(j in seq_len(ncol(p))) {
      lp <- qlogis(p[,j]); f <- glm(y~offset(lp),family=binomial(),control=glm.control(maxit=100,epsilon=1e-10))
      a <- as.numeric(coef(f)[1]);if(!isTRUE(f$converged)||!is.finite(a))stop("Intercept update failed")
      alpha[j]<-a;z[,j]<-eng$clip_prob(plogis(lp+a))
      if(abs(mean(z[,j])-mean(y))>1e-5)stop("Recalibration-in-the-large did not match observed event rate")
    }
    list(p=z,alpha=alpha)
  }
  fullmask <- rep(TRUE,length(yE))
  original_fixed <- fixed_eval(yE,pE,drawE,fullmask,"External full cohort fixed predictions",mets=metrics)
  updated <- recalibrate(yE,pE)
  check("Full external intercept shifts reproduce original calibration intercept",same_num(updated$alpha,ext0[primary,"Calibration_intercept"],1e-6))
  check("Intercept update independent frozen-risk calculation",same_num(updated$alpha,c(-0.17979485706520562,-0.11640679829040325),1e-6))
  check("Full external recalibration preserves ranks",all(vapply(seq_along(primary),function(j)identical(rank(pE[,j]),rank(updated$p[,j])),logical(1))))
  recal <- fixed_eval(yE,pE,drawE,fullmask,"External recalibration refit within each cluster draw",mets=metrics,transform=recalibrate)
  check("Intercept update: full sample calibration-in-the-large",all(abs(recal$point[,"Calibration_intercept"])<1e-5)&&all(abs(recal$point[,"O_E_ratio"]-1)<1e-5))
  check("Intercept update: rank-based metrics and calibration slope unchanged",same_num(recal$point[,c("AUC","AUPRC","Calibration_slope")],ext0[,c("AUC","AUPRC","Calibration_slope")],1e-6))
  vr <- "Intercept updated and evaluated in the same eICU sample (apparent); refit intercept within each fixed-prediction cluster draw; NOT independent validation"
  recal_perf <- rbind(summarize_perf(original_fixed,"eICU-CRD","Intercept_recalibration","Before_update_fixed",ve),summarize_perf(recal,"eICU-CRD","Intercept_recalibration","After_update_apparent",vr))
  recal_gain <- rbind(summarize_gain(original_fixed,"eICU-CRD","Intercept_recalibration","Before_update_fixed",ve),summarize_gain(recal,"eICU-CRD","Intercept_recalibration","After_update_apparent",vr))
  recal_abs <- compare_absolute(original_fixed,recal,"eICU-CRD","Intercept_recalibration","Original_fixed","Updated_apparent",vr)
  recal_gc <- compare_gain(original_fixed,recal,"eICU-CRD","Intercept_recalibration","Original_fixed","Updated_apparent",vr)
  recal_shifts <- rows(lapply(primary,function(nm){
    # Before-update calibration intercept in each draw equals fitted shift.
    a<-original_fixed$boot[,nm,"Calibration_intercept"];ci<-bounds(a,ne,paste(nm,"intercept shift"));data.frame(model=nm,intercept_shift=unname(updated$alpha[nm]),
      lower_95CI=ci[1],upper_95CI=ci[2],slope_fixed_in_update=1,mean_original_risk=mean(pE[,nm]),mean_updated_risk=mean(updated$p[,nm]),observed_risk=mean(yE),validation=vr)
  }))
  check("Recalibration output row counts",nrow(recal_perf)==36L&&nrow(recal_gain)==8L&&nrow(recal_abs)==8L&&nrow(recal_gc)==4L&&nrow(recal_shifts)==2L)
  # Calibration curves: original frozen external and apparent intercept update.
  # Use descriptive risk bins with ties kept together by unique quantiles.
  cal_bins <- function(y,p,nm,stage) {
    cuts <- unique(as.numeric(quantile(p,seq(0,1,.1),names=FALSE,type=7)))
    if(length(cuts)<2L)stop("Cannot form calibration groups")
    g <- cut(p,cuts,include.lowest=TRUE,labels=FALSE)
    rows(lapply(sort(unique(g)),function(k){ix<-which(g==k);data.frame(model=nm,stage=stage,bin=k,n=length(ix),events=sum(y[ix]),mean_predicted=mean(p[ix]),observed=mean(y[ix]),min_risk=min(p[ix]),max_risk=max(p[ix]))}))
  }
  recal_bins<-rows(lapply(primary,function(nm)rbind(cal_bins(yE,pE[,nm],nm,"Original_frozen"),cal_bins(yE,updated$p[,nm],nm,"Updated_apparent"))))
  for(nm in c("recal_perf","recal_gain","recal_abs","recal_gc","recal_shifts","recal_bins"))write.csv(get(nm),file.path(tabdir,paste0(toupper(nm),".csv")),row.names=FALSE,na="")

  msg("Step 4/6: discharge ascertainment and eICU IMV entry-restricted proxy")
  # Preserve the primary estimand: hospital death within 28 days after L24.
  # Discharge alive is not known 28-day survival; no post-discharge inference.
  parse_time <- function(x){z<-as.character(x);t<-as.POSIXct(z,format="%Y-%m-%d %H:%M:%OS",tz="UTC");if(any(!is.na(z)&is.na(t)))stop("Unparseable MIMIC timestamp");t}
  knownM <- get_num(dm,"hospital_expire_flag")%in%c(0,1)
  statusE <- tolower(trimws(as.character(de$hospitaldischargestatus)))
  knownE <- statusE%in%c("alive","expired")
  aliveM <- ifelse(knownM,get_num(dm,"hospital_expire_flag")==0,NA)
  aliveE <- ifelse(knownE,statusE=="alive",NA)
  hM <- as.numeric(difftime(parse_time(dm$dischtime),parse_time(dm$landmark_time),units="days"))
  uM <- as.numeric(difftime(parse_time(dm$icu_outtime),parse_time(dm$landmark_time),units="days"))
  hE <- (get_num(de,"hospitaldischargeoffset")-get_num(de,"landmark_offset_min"))/1440
  uE <- (get_num(de,"unitdischargeoffset")-get_num(de,"landmark_offset_min"))/1440
  check("Unknown hospital discharge status audit",sum(!knownM)==0L&&sum(!knownE)==22L&&sum(yE[!knownE])==0L)
  check("All observed exit times after landmark",all(hM[is.finite(hM)]>0)&&all(uM[is.finite(uM)]>0)&&all(hE[is.finite(hE)]>0)&&all(uE[is.finite(uE)]>0))
  discharge_counts <- function(db,y,known,alive,h,u){
    n<-length(y)
    f<-function(label,k,den=n,day=NA_integer_)data.frame(dataset=db,characteristic=label,day_after_landmark=day,n=k,denominator=den,percent=if(den>0)100*k/den else NA_real_)
    a<-rbind(f("Primary 28-day in-hospital death",sum(y)),f("Hospital discharge status unknown",sum(!known)),
      f("Primary non-events with unknown hospital status",sum(y[!known]==0)),f("Hospital exit time missing",sum(!is.finite(h))),f("ICU exit time missing",sum(!is.finite(u))))
    for(day in c(7L,28L)) {
      # If a known exit is later than day d, the patient did not discharge by d.
      # If exit occurred by d with missing status, alive-discharge is unknown.
      z<-ifelse(is.finite(h)&h>day,0,ifelse(is.finite(h)&h>=0&h<=day&known,as.numeric(alive),NA_real_))
      a<-rbind(a,f("Confirmed live hospital discharge by day",sum(z==1,na.rm=TRUE),day=day),
        f("Unknown live-discharge classification by day",sum(is.na(z)),day=day),
        f("ICU exit by day (including death/transfer)",sum(is.finite(u)&u>=0&u<=day),day=day),
        f("Unknown hospital status and hospital exit by day",sum(!known&is.finite(h)&h>=0&h<=day),day=day))
    }
    a
  }
  discharge <- rbind(discharge_counts("MIMIC-IV",yM,knownM,aliveM,hM,uM),discharge_counts("eICU-CRD",yE,knownE,aliveE,hE,uE))
  # Independent cross-check against the original cohort exports, aligned to
  # R2 IDs: confirmed live hospital discharge at days 7/28 after landmark.
  ld <- discharge[discharge$characteristic=="Confirmed live hospital discharge by day",]
  check("Confirmed live discharge counts",identical(as.integer(ld$n),c(386L,761L,1119L,1792L)))
  ud <- discharge[discharge$characteristic=="Unknown hospital status and hospital exit by day",]
  check("Unknown-status hospital exits by day",identical(as.integer(ud$n),c(0L,0L,12L,21L)))
  discharge_sens <- fixed_eval(yE,pE,drawE,knownE,"Exclude unknown hospital status",mets=metrics)
  check("Discharge sensitivity population",discharge_sens$n==2090L&&discharge_sens$events==249L)
  discharge_perf<-rbind(summarize_perf(original_fixed,"eICU-CRD","Discharge_status","Full_cohort_fixed",ve),summarize_perf(discharge_sens,"eICU-CRD","Discharge_status","Known_status_only",ve))
  discharge_gain<-rbind(summarize_gain(original_fixed,"eICU-CRD","Discharge_status","Full_cohort_fixed",ve),summarize_gain(discharge_sens,"eICU-CRD","Discharge_status","Known_status_only",ve))
  discharge_gc<-compare_gain(original_fixed,discharge_sens,"eICU-CRD","Discharge_status","Full_cohort_fixed","Known_status_only",ve)
  # Same eICU patients, original MIMIC model; ONLY external IMV definition
  # changes. Reimpute other missing predictors once to maintain consistency.
  # This is a measurement-perturbation analysis, not a verified real-time model.
  proxies <- lapply(proxyfields,function(v)get_num(de,v)); names(proxies)<-primary
  old <- lapply(c("imv_status_12h","imv_status_24h"),function(v)get_num(de,v));names(old)<-primary
  check("Entry-restricted proxy values and positive counts",all(vapply(proxies,function(z)all(z%in%c(0,1)),logical(1)))&&
    identical(as.integer(vapply(proxies,sum,numeric(1))),c(143L,131L)))
  check("Original IMV positives and proxy changes",identical(as.integer(vapply(old,sum,numeric(1))),c(520L,453L))&&
    identical(as.integer(vapply(primary,function(nm)sum(old[[nm]]==1&proxies[[nm]]==0),numeric(1))),c(377L,322L)))
  imv_cross <- rows(lapply(seq_along(primary),function(j){nm<-primary[j];rows(lapply(0:1,function(a)rows(lapply(0:1,function(b){mask<-old[[nm]]==a&proxies[[nm]]==b;data.frame(model=nm,cutoff_h=c(12,24)[j],original_imv=a,entry_restricted_proxy=b,n=sum(mask),events=sum(yE[mask]),cohort_n=length(yE))}))))}))
  proxy_prob <- pE; proxy_mi_matrix<-list();proxy_logs<-list();proxy_missing<-list()
  pp <- file.path(cpdir,"proxy_full.rds");eng$recover_checkpoint(pp)
  if(file.exists(pp)){
    saved<-readRDS(pp);check("Proxy checkpoint identity",identical(saved$signature,signature))
    proxy_prob<-saved$p;proxy_mi_matrix<-saved$matrix;proxy_logs<-saved$logs;proxy_missing<-saved$missing
  }else{
    for(j in seq_along(primary)){
      nm<-primary[j];v<-original[[nm]];iv<-c("imv_status_12h","imv_status_24h")[j]
      d<-de[,c(outcome,v),drop=FALSE];d[[iv]]<-proxies[[nm]]
      mi<-eng$run_mice_imputation(df=d,variables=v,outcome=outcome,dataset_name=paste("eICU IMV entry-restricted",nm),m=20L,maxit=10L,seed=seed+2000L+j,donors=5L,include_outcome_as_predictor=FALSE,print_flag=FALSE)
      pm<-mi$mids$predictorMatrix
      check(paste(nm,"Proxy imputation outcome excluded"),all(pm[,outcome]==0)&&all(pm[outcome,]==0)&&mi$mids$method[[outcome]]==""&&mi$mids$method[[iv]]==""&&length(mi$completed)==20L)
      check(paste(nm,"Proxy unchanged across imputations"),all(vapply(mi$completed,function(z)same_num(z[[iv]],proxies[[nm]]),logical(1))))
      proxy_prob[,nm]<-eng$predict_mi_model_set(locked[[nm]],mi$completed)
      proxy_mi_matrix[[nm]]<-data.frame(model=nm,target=rep(rownames(pm),times=ncol(pm)),auxiliary=rep(colnames(pm),each=nrow(pm)),used=as.integer(pm))
      proxy_missing[[nm]]<-data.frame(model=nm,predictor=v,missing=vapply(d[v],function(z)sum(!is.finite(z)),integer(1)),n=nrow(d))
      ev<-mi$logged_events;proxy_logs[[nm]]<-if(is.null(ev)||!nrow(ev))data.frame(model=nm,it=NA_integer_,im=NA_integer_,dep="",meth="",out="No logged events")else data.frame(model=nm,it=ev$it,im=ev$im,dep=as.character(ev$dep),meth=as.character(ev$meth),out=as.character(ev$out))
    }
    eng$save_checkpoint(list(signature=signature,p=proxy_prob,matrix=proxy_mi_matrix,logs=proxy_logs,missing=proxy_missing),pp)
  }
  check("Proxy probabilities complete",identical(dim(proxy_prob),dim(pE))&&identical(colnames(proxy_prob),primary)&&all(is.finite(proxy_prob))&&all(proxy_prob>0&proxy_prob<1))
  proxy_mi_matrix<-rows(proxy_mi_matrix);proxy_logs<-rows(proxy_logs);proxy_missing<-rows(proxy_missing)
  check("Stored proxy actual imputation matrices",nrow(proxy_mi_matrix)==242L&&all(proxy_mi_matrix$used[proxy_mi_matrix$auxiliary==outcome|proxy_mi_matrix$target==outcome]==0))
  if(any(proxy_logs$out!="No logged events"))review_notes<-c(review_notes,"Proxy MICE logged events: inspect PROXY_MI_EVENTS")
  proxy_eval<-fixed_eval(yE,proxy_prob,drawE,fullmask,"eICU entry-restricted IMV proxy",mets=metrics)
  vp<-"Entry-restricted proxy; eICU outcome-excluded MI repeated once, MIMIC model frozen; fixed-risk hospital-cluster CI; no proof of real-time availability"
  proxy_perf<-rbind(summarize_perf(original_fixed,"eICU-CRD","IMV_timing_proxy","Original_IMV_fixed",ve),summarize_perf(proxy_eval,"eICU-CRD","IMV_timing_proxy","Entry_restricted_proxy",vp))
  proxy_gain<-rbind(summarize_gain(original_fixed,"eICU-CRD","IMV_timing_proxy","Original_IMV_fixed",ve),summarize_gain(proxy_eval,"eICU-CRD","IMV_timing_proxy","Entry_restricted_proxy",vp))
  proxy_abs<-compare_absolute(original_fixed,proxy_eval,"eICU-CRD","IMV_timing_proxy","Original_IMV_fixed","Entry_restricted_proxy",vp)
  proxy_gc<-compare_gain(original_fixed,proxy_eval,"eICU-CRD","IMV_timing_proxy","Original_IMV_fixed","Entry_restricted_proxy",vp)
  for(nm in c("discharge","discharge_perf","discharge_gain","discharge_gc","imv_cross","proxy_perf","proxy_gain","proxy_abs","proxy_gc","proxy_mi_matrix","proxy_logs","proxy_missing"))write.csv(get(nm),file.path(tabdir,paste0(toupper(nm),".csv")),row.names=FALSE,na="")
  write.csv(qc,file.path(out_dir,"R7_QC_partial.csv"),row.names=FALSE,na="")

  msg("Step 5/6: decision curve analysis, original 5%-30% threshold grid")
  # DCA net benefit = TP/n - FP/n * threshold/(1-threshold).
  # No intervention is specified/validated; this is EXPLORATORY.
  dca <- function(y,p) {
    stopifnot(length(y)==nrow(p),all(y%in%c(0,1)),all(is.finite(p)),all(p>=0&p<=1))
    z<-t(vapply(thresholds,function(t){w<-t/(1-t);a<-p[,1]>=t;b<-p[,2]>=t;
      n12<-(sum(a&y==1)-w*sum(a&y==0))/length(y);n24<-(sum(b&y==1)-w*sum(b&y==0))/length(y);na<-mean(y)-(1-mean(y))*w;
      c(NB_M12=n12,NB_M24=n24,NB_TreatAll=na,NB_TreatNone=0,DeltaNB_M24_minus_M12=n24-n12,DeltaNB_M24_minus_All=n24-na)},numeric(6)))
    rownames(z)<-NULL;z
  }
  nb_names<-c("NB_M12","NB_M24","NB_TreatAll","NB_TreatNone","DeltaNB_M24_minus_M12","DeltaNB_M24_minus_All")
  # Only this step needs new refits. R2 did not save train/test risks for
  # each internal draw; ROC/calibration curve grids cannot reconstruct DCA.
  # Exactly reproduce R2's sample, MI seeds and grouped CV for every draw.
  # Check its performance optimism against R2 to independently validate replay.
  dca_worker <- function(i)tryCatch({
    ix<-drawM[[i]];yb<-yM[ix];boot<-dm[ix,c(outcome,allpred),drop=FALSE]
    mi<-eng$run_model_specific_mice(df=boot,specs=original,outcome=outcome,dataset_name=paste("MIMIC internal DCA bootstrap",i),
      seed=seed+300000L+i*10L,include_outcome_as_predictor=FALSE,print_flag=FALSE)
    cb<-lapply(mi,function(z)z$completed)
    fits<-eng$fit_all_mi_models(imputed_data_by_model=cb,specs=original,outcome=outcome,foldid=foldsM[[i]],lambda_choice="lambda.min")
    ptrain<-do.call(cbind,lapply(primary,function(nm)eng$predict_mi_model_set(fits[[nm]],cb[[nm]])))
    ptest<-do.call(cbind,lapply(primary,function(nm)eng$predict_mi_model_set(fits[[nm]],completedM[[nm]])))
    colnames(ptrain)<-colnames(ptest)<-primary
    mt<-metric_matrix(yb,ptrain);me<-metric_matrix(yM,ptest);dif<-max(abs(mt-me-i0[i,primary,metrics]))
    # Retain paired threshold-specific optimism and aggregate QC only.
    bt<-dca(yb,ptrain);be<-dca(yM,ptest)
    logs<-sum(vapply(mi,function(z)if(is.null(z$logged_events))0L else nrow(z$logged_events),integer(1)))
    list(ok=TRUE,iteration=i,train=bt,test=be,metric_optimism_max_abs_difference=dif,logged=logs)
  },error=function(e)list(ok=FALSE,iteration=i,error=conditionMessage(e)))
  if(workers==2L)future::plan(future::multisession,workers=2L)else future::plan(future::sequential)
  ir<-eng$run_checkpointed_batches(seq_len(ni),dca_worker,file.path(cpdir,"DCA_internal_B200.rds"),10L,workers>1L,"R7 MIMIC DCA full-refit bootstrap")
  future::plan(future::sequential)
  good<-vapply(ir,function(z)isTRUE(z$ok),logical(1))
  if(!all(good)){
    failed<-rows(lapply(ir[!good],function(z)data.frame(iteration=z$iteration,error=z$error)))
    write.csv(failed,file.path(out_dir,"R7_DCA_failed_draws.csv"),row.names=FALSE)
    stop("Internal DCA refits incomplete: rerun unchanged to retry failed iterations")
  }
  dca_replay<-rows(lapply(ir,function(z)data.frame(iteration=z$iteration,metric_optimism_max_abs_difference=z$metric_optimism_max_abs_difference,mice_logged_events=z$logged)))
  check("All internal DCA full-refit iterations successful",nrow(dca_replay)==ni&&identical(as.integer(dca_replay$iteration),seq_len(ni)))
  check("Internal DCA replay matches R2 full-refit metric optimism",all(is.finite(dca_replay$metric_optimism_max_abs_difference))&&max(dca_replay$metric_optimism_max_abs_difference)<1e-6,
    paste("Maximum metric-optimism deviation:",max(dca_replay$metric_optimism_max_abs_difference)))
  if(sum(dca_replay$mice_logged_events)>0L)review_notes<-c(review_notes,"Internal DCA replay MICE logged events; inspect DCA_REPLAY")
  write.csv(dca_replay,file.path(tabdir,"DCA_REPLAY.csv"),row.names=FALSE)
  app_dca<-dca(yM,pM);ext_dca<-dca(yE,pE)
  # Treat-all and treat-none are reference strategies, not fitted models;
  # use their original cohort net benefits without optimism correction.
  opt<-Reduce(`+`,lapply(ir,function(z)z$train-z$test))/ni
  corrected<-app_dca
  corrected[,c("NB_M12","NB_M24")]<-app_dca[,c("NB_M12","NB_M24")]-opt[,c("NB_M12","NB_M24")]
  corrected[,"DeltaNB_M24_minus_M12"]<-corrected[,"NB_M24"]-corrected[,"NB_M12"]
  corrected[,"DeltaNB_M24_minus_All"]<-corrected[,"NB_M24"]-corrected[,"NB_TreatAll"]
  check("Internal DCA paired optimism identity",same_num(corrected[,"DeltaNB_M24_minus_M12"],app_dca[,"DeltaNB_M24_minus_M12"]-opt[,"DeltaNB_M24_minus_M12"]))
  # Historical external DCA RNG and sorted hospital split, distinct from B500
  # primary performance bootstrap. Explicitly restore the R2 RNG afterward.
  RNGkind("Mersenne-Twister",normal.kind="Inversion",sample.kind="Rejection");set.seed(20261018L)
  hosp<-split(seq_along(yE),cl);nh<-length(hosp)
  edca<-array(NA_real_,c(ndca,length(thresholds),length(nb_names)),dimnames=list(NULL,NULL,nb_names))
  for(i in seq_len(ndca)){
    ix<-unlist(hosp[sample.int(nh,nh,replace=TRUE)],use.names=FALSE)
    edca[i,,]<-dca(yE[ix],pE[ix,,drop=FALSE])
    if(i%%250L==0L)msg("External DCA ",i,"/",ndca)
  }
  RNGkind("L'Ecuyer-CMRG",normal.kind="Inversion",sample.kind="Rejection")
  check("External DCA B1000 all finite",all(is.finite(edca))&&same_num(edca[,,"DeltaNB_M24_minus_M12"],edca[,,"NB_M24"]-edca[,,"NB_M12"]))
  check("DCA zero treat-none and point delta identity",all(corrected[,"NB_TreatNone"]==0)&&all(ext_dca[,"NB_TreatNone"]==0)&&same_num(ext_dca[,"DeltaNB_M24_minus_M12"],ext_dca[,"NB_M24"]-ext_dca[,"NB_M12"]))
  dca_long<-rbind(rows(lapply(nb_names,function(nm)data.frame(dataset="MIMIC-IV",threshold=thresholds,metric=nm,apparent=app_dca[,nm],mean_optimism=if(nm%in%c("NB_M12","NB_M24","DeltaNB_M24_minus_M12"))opt[,nm]else if(nm=="DeltaNB_M24_minus_All")opt[,"NB_M24"]else 0,
    estimate=corrected[,nm],lower_95CI=NA_real_,upper_95CI=NA_real_,bootstrap_n=ni,validation="Internal optimism-corrected NB; 200 full MI+ridge refits; no CI"))),
    rows(lapply(nb_names,function(nm)data.frame(dataset="eICU-CRD",threshold=thresholds,metric=nm,apparent=NA_real_,mean_optimism=NA_real_,estimate=ext_dca[,nm],
      lower_95CI=apply(edca[,,nm],2,quantile,.025,names=FALSE,type=7),upper_95CI=apply(edca[,,nm],2,quantile,.975,names=FALSE,type=7),bootstrap_n=ndca,validation="External fixed-risk hospital-cluster pointwise percentile CI; no MI repeated"))))
  dca_selected<-dca_long[vapply(dca_long$threshold,function(t)any(abs(selected_thresholds-t)<1e-9),logical(1)),,drop=FALSE]
  dca_counts <- rows(lapply(c("MIMIC-IV","eICU-CRD"),function(db){y<-if(db=="MIMIC-IV")yM else yE;p<-if(db=="MIMIC-IV")pM else pE;rows(lapply(primary,function(nm)rows(lapply(selected_thresholds,function(t){pos<-p[,nm]>=t;data.frame(dataset=db,model=nm,threshold=t,n=length(y),events=sum(y),classified_high_risk=sum(pos),TP=sum(pos&y==1),FP=sum(pos&y==0),FN=sum(!pos&y==1),TN=sum(!pos&y==0),note="Descriptive fixed point predictions; hypothetical classification only, not an observed treatment decision")}))))}))
  check("DCA table dimensions",nrow(dca_long)==2L*length(thresholds)*length(nb_names)&&nrow(dca_selected)==2L*6L*6L&&nrow(dca_counts)==2L*2L*6L)
  check("DCA count arithmetic",all(dca_counts$TP+dca_counts$FP==dca_counts$classified_high_risk)&&all(dca_counts$TP+dca_counts$FN==dca_counts$events)&&all(dca_counts$TP+dca_counts$FP+dca_counts$FN+dca_counts$TN==dca_counts$n))
  # Save private fixed predictions and draw arrays for future figure checks.
  # IDs and patient-level predictions are NOT put into the shareable workbook.
  eng$save_checkpoint(list(signature=signature,pM=pM,pE=pE,pE_recalibrated=updated$p,pE_proxy=proxy_prob,knownE=knownE,
    MIMIC_keys=dm[,c("subject_id","hadm_id","stay_id")],EICU_keys=de[,c("uniquepid","patienthealthsystemstayid","patientunitstayid","hospitalid")],
    yM=yM,yE=yE,external_fixed_draws=drawE,internal_dca=ir,external_dca=edca),file.path(privdir,"R7_private_bundle.rds"))

  msg("Step 6/6: assemble aggregate workbook and publication tables")
  boot_audit<-rbind(rows(all_boot_audit),data.frame(analysis=c("MIMIC DCA full-refit","eICU DCA fixed predictions"),requested=c(ni,ndca),successful=c(ni,ndca),failed=c(0L,0L),note=c("Full MI + grouped CV + ridge re-run; paired internal optimism","Frozen external predictions; original B1000 cluster seed")))
  check("All planned supporting analyses represented",nrow(recal_perf)==36L&&nrow(discharge_perf)==36L&&nrow(proxy_perf)==36L&&nrow(group_gain)==48L&&nrow(imv_cross)==8L&&nrow(boot_audit)==18L,
    paste("Bootstrap audit rows:",nrow(boot_audit)))
  check("No primary model replacement",same_num(metric_matrix(yM,pM),app0)&&same_num(metric_matrix(yE,pE),ext0)&&identical(input_hash,as.character(tools::md5sum(c(paths,bp,ep)))))
  validation_notes <- data.frame(section=c("Primary analysis","Diagnosis","Primary diagnostic subgroup","New blood gas S7","Fixed-prediction uncertainty","Recalibration","Discharge","IMV timing proxy","DCA internal","DCA external","Clinical utility","Performance metrics","Multiplicity"),
    note=c("R2 primary results untouched. Original unrecalibrated external validation is primary.",
      "Any-position explicit AECOPD or ARF; diagnostic information can be recorded after L24. Fixed predictions evaluated within subgroups; no restricted-cohort model redevelopment.",
      "MIMIC first-listed hospital code versus eICU diagnosis designated primary. Not harmonized ICU admission reasons. Other-known-primary excludes missing usable codes. Report subgroup sizes and wide uncertainty.",
      "Original S7 approach: apparent MIMIC predictions and frozen external predictions; whole-cohort paired resampling then subset. R7 adds scaled Brier. Historical point estimates checked; historical CI RNG not provided.",
      "B500 conditional CIs for subgroup, recalibration, discharge and proxy use fixed point predictions (except intercept re-estimation); these CIs do not repeat imputation or development and are not the R2 primary CIs. No internal optimism correction for subgroup results.",
      "Fit logit(p_updated)=alpha+logit(p_original) on eICU pooled risks; intercept only, no slope change. Refit alpha in each fixed-risk hospital draw and evaluate in that same draw. Apparent local update, not independent validation or a deployable recalibrated model.",
      "Outcome remains 28-day post-landmark in-hospital death. Confirmed alive discharge is not verified post-discharge survival. Exclude only 22 unknown hospital-status patients in sensitivity; no refitting.",
      "External proxy based on evidence entered by cutoff per EICU-E-v2 SQL. No active evidence is not confirmed absence of IMV. Reimpute missing predictors once using proxy; frozen MIMIC fits. Proxy analysis changes measurement and imputation jointly; not a full real-time leakage audit.",
      "200 patient-level full refit/reimputation replicates; original 20x20 predictions, grouped CV, R2 seed. Threshold-specific optimism correction, no internal CI. Treat-all/none not fitted and not optimism-corrected.",
      "1000 hospital-cluster resamples of fixed point predictions with original DCA RNG/seed. No imputation repeated; pointwise uncertainty conditional on fitted models and imputed risks.",
      "5%-30% thresholds are hypothetical, not specified interventions. DCA is exploratory, not proof of treatment effectiveness or clinical implementation benefit.",
      "AUC, AUPRC, Brier and scaled Brier; lower Brier is better. Positive paired gains favor later information. Scaled Brier uses each evaluated sample event rate; between-subgroup contrasts use subgroup-specific null Brier scores.",
      "All additional analyses exploratory/supportive; no multiplicity adjustment or performance-based selection."))
  runtime<-data.frame(version=version,public_release_revision=public_release_revision,mode=run_mode,
    started=as.character(start_time),completed=as.character(Sys.time()),elapsed_minutes=as.numeric(difftime(Sys.time(),start_time,units="mins")),workers=workers,
    R=R.version.string,platform=R.version$platform,collate=Sys.getlocale("LC_COLLATE"))
  status_notes<-data.frame(status=if(length(review_notes))"REVIEW"else"PASS",note=if(length(review_notes))review_notes else "All requested checks completed. PASS is computational, not evidence of clinical benefit.")
  report<-list(QC_CHECKS=qc,PROVENANCE=provenance,RUNTIME=runtime,STATUS_NOTES=status_notes,ANALYSIS_NOTES=validation_notes,PRIMARY_PERFORMANCE=primary_perf,PRIMARY_PAIRED=primary_inc,
    SUBGROUP_COUNTS=group_counts,SUBGROUP_PERFORMANCE=group_perf,SUBGROUP_PAIRED=group_gain,SUBGROUP_CONTRASTS=group_contrasts,S7_HISTORICAL=historical,
    RECALIBRATION_SHIFTS=recal_shifts,RECALIBRATION_PERF=recal_perf,RECALIBRATION_PAIRED=recal_gain,RECALIBRATION_ABS=recal_abs,RECALIBRATION_GAIN=recal_gc,RECALIBRATION_BINS=recal_bins,
    DISCHARGE_COUNTS=discharge,DISCHARGE_PERFORMANCE=discharge_perf,DISCHARGE_PAIRED=discharge_gain,DISCHARGE_GAIN=discharge_gc,
    IMV_PROXY_CROSSTAB=imv_cross,IMV_PROXY_PERFORMANCE=proxy_perf,IMV_PROXY_PAIRED=proxy_gain,IMV_PROXY_ABS=proxy_abs,IMV_PROXY_GAIN=proxy_gc,PROXY_MI_MATRIX=proxy_mi_matrix,PROXY_MI_EVENTS=proxy_logs,PROXY_MISSING=proxy_missing,
    DCA_CURVES=dca_long,DCA_SELECTED=dca_selected,DCA_DECISION_COUNTS=dca_counts,DCA_REPLAY=dca_replay,BOOTSTRAP_QC=boot_audit,BOOTSTRAP_REPLAY=replay)
  check("Report sheets valid",!anyDuplicated(names(report))&&all(nchar(names(report))<=31L)&&all(vapply(report,function(z)is.data.frame(z)&&!anyDuplicated(names(z)),logical(1))))
  report$QC_CHECKS<-qc
  for(nm in names(report))write.csv(report[[nm]],file.path(tabdir,paste0(nm,".csv")),row.names=FALSE,na="")
  wb<-openxlsx::createWorkbook();header<-openxlsx::createStyle(fgFill="#24415A",fontColour="#FFFFFF",textDecoration="bold",wrapText=TRUE)
  for(nm in names(report)){
    d<-as.data.frame(report[[nm]],stringsAsFactors=FALSE)
    openxlsx::addWorksheet(wb,nm,gridLines=FALSE);openxlsx::writeData(wb,nm,d,headerStyle=header,withFilter=nrow(d)>0L,keepNA=FALSE)
    openxlsx::freezePane(wb,nm,firstRow=TRUE);openxlsx::setRowHeights(wb,nm,rows=1L,heights=30)
    widths<-vapply(seq_along(d),function(j)max(12,min(70,max(c(nchar(names(d)[j])+2,nchar(as.character(d[[j]]))+2),na.rm=TRUE))),numeric(1))
    openxlsx::setColWidths(wb,nm,cols=seq_along(widths),widths=widths)
  }
  outfile<-file.path(out_dir,"R7_RESULTS.xlsx");openxlsx::saveWorkbook(wb,outfile,overwrite=TRUE)
  stopifnot(file.exists(outfile),identical(openxlsx::getSheetNames(outfile),names(report)))
  writeLines(capture.output(sessionInfo()),file.path(out_dir,"R7_sessionInfo.txt"))
  writeLines(c("R7 COMPUTATION COMPLETE",paste("Version:",version),paste("Public release:",public_release_revision),paste("Completed:",Sys.time()),"R2-R6 results not overwritten. Keep Private/Checkpoints local."),file.path(out_dir,"R7_COMPLETE.txt"))
  if(length(review_notes))writeLines(c("R7 REVIEW",paste("Version:",version),paste("Public release:",public_release_revision),review_notes,"Inspect R7_RESULTS.xlsx locally before sharing any aggregate outputs."),file.path(out_dir,"R7_REVIEW.txt"))else
    writeLines(c("R7 PASS",paste("Version:",version),paste("Public release:",public_release_revision),paste("QC checks:",nrow(qc)),"All planned supporting analyses completed. PASS concerns computation/QC, not favorable findings.","Review aggregate disclosure permissions before sharing results."),file.path(out_dir,"R7_PASS.txt"))
  print(recal_shifts,row.names=FALSE);print(group_gain,row.names=FALSE);print(proxy_gain,row.names=FALSE)
  msg("R7 completed in ",round(runtime$elapsed_minutes,2)," minutes. Report: ",outfile)
  invisible(outfile)
}

tryCatch(r7_main(),error=function(e){
  for(f in c("R7_PASS.txt","R7_REVIEW.txt","R7_COMPLETE.txt")){p<-file.path(out_dir,f);if(file.exists(p))unlink(p)}
  writeLines(c("R7 FAILED",paste("Time:",Sys.time()),conditionMessage(e),
    "Do not use incomplete results. Preserve checkpoints; rerun unchanged to resume. Inspect R7_FAILED.txt and any failed-draw CSV locally."),file.path(out_dir,"R7_FAILED.txt"))
  stop("R7 failed: ",conditionMessage(e),"\nSee R7_FAILED.txt in ",out_dir,call.=FALSE)
})
