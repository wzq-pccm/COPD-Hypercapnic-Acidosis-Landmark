# ============================================================================
# R4_Equal_Window_and_Predictor_Ablation.R
# COPD and documented hypercapnic acidosis: common 24-h landmark analysis
# Public reproducibility script | R4 public release v1
#
# Requires formal R0 and R2 outputs from the same local data and R environment.
# R2 supplies the verified, data-free R2_engine.R in its result directory.
# The two input modes (historical Excel or SQL exports) are handled by R00/R0.
# Run the entire script from the project root, or set COPD_PROJECT_ROOT.
#
# S6: joint complete-case analysis and predictor-exclusion sensitivities.
# S15: equal-width HR/SpO2 windows; only the 24-h model is re-estimated.
# All full-cohort variants use the original outcome-excluded MI, ridge,
# M=20, maxit=10, PMM donors=5, and 10-fold CV. They replay R2's sampling
# and seed schedules (not necessarily identical imputed values). Internal
# validation uses 200 patient bootstraps; external validation uses 500
# hospital-cluster bootstraps. Complete-case fits use the original separate
# subset/seed schedule without MI. R2 fits and results are never overwritten.
#
# COPD_R4_MODE=smoke reduces MI/bootstrap for NEW fits only and still requires
# formal R2; its separate output directory is not for publication.
# COPD_R4_WORKERS=1 or 2 (default 2). COPD_R4_RESTART_CHECKPOINTS=1 deliberately
# discards R4 checkpoints in the selected output directory; default 0 resumes
# only when the saved signature matches. Do not reuse older release checkpoints.
# Do not install/upgrade packages during the analysis; match the R2 environment.
# Keep results_private, patient predictions, RDS objects and checkpoints local.
# Review disclosure permissions before sharing any aggregate/parameter outputs.
# Public changes: portable paths, dependency checks, release/checkpoint
# provenance, status checks and input-integrity checks. No statistical changes.
# ============================================================================

PROJECT_ROOT <- normalizePath(Sys.getenv("COPD_PROJECT_ROOT", unset="."),
                              winslash="/", mustWork=TRUE)
data_dir <- Sys.getenv("COPD_RESULTS_DIR", unset=file.path(PROJECT_ROOT,"results_private"))
r0_dir <- Sys.getenv("COPD_REVISION_R0_DIR", unset=file.path(data_dir,"R0_Data_QC"))
# Inherit the R2 output override unless explicitly selecting a reviewed archive.
r2_default <- Sys.getenv("COPD_REVISION_R2_DIR", unset="")
if(!nzchar(r2_default)) r2_default <- file.path(data_dir,"R2_Primary_Model")
r2_dir <- Sys.getenv("COPD_R4_R2_INPUT_DIR", unset=r2_default)
run_mode <- Sys.getenv("COPD_R4_MODE", unset="final") # final | smoke
if(!run_mode %in% c("final","smoke")) stop("COPD_R4_MODE must be final or smoke")
restart_flag <- Sys.getenv("COPD_R4_RESTART_CHECKPOINTS", unset="0")
if(!restart_flag %in% c("0","1")) stop("COPD_R4_RESTART_CHECKPOINTS must be 0 or 1")
restart_checkpoints <- identical(restart_flag,"1")
out_dir <- Sys.getenv("COPD_R4_OUTPUT_DIR", unset=file.path(data_dir,"R4_Equal_Window_Ablation"))
if(run_mode=="smoke") out_dir <- paste0(out_dir,"_SMOKE_NOT_FOR_PUBLICATION")
# Never allow the output folder to be an input folder or its ancestor.
canon <- function(x) tolower(normalizePath(x,winslash="/",mustWork=FALSE))
if(any(vapply(c(r0_dir,r2_dir),function(x) {
  a <- canon(out_dir); b <- canon(x)
  identical(a,b)||startsWith(a,paste0(b,"/"))||startsWith(b,paste0(a,"/"))
},logical(1)))) stop("R4 output must be separate from R0/R2 input directories")
dir.create(out_dir,recursive=TRUE,showWarnings=FALSE)
if(!dir.exists(out_dir)) stop("Cannot create R4 output directory")
status_files <- c("R4_PASS.txt","R4_REVIEW.txt","R4_FAILED.txt","R4_COMPLETE.txt","R4_SMOKE_COMPLETE.txt")
for(f in status_files) { p <- file.path(out_dir,f); if(file.exists(p)&&unlink(p)!=0L) stop("Cannot clear stale marker: ",p) }

r4_main <- function() {
  version <- "R4_EQUAL_WINDOW_ABLATION_20261130_v1"
  public_release_revision <- "R4_PUBLIC_v1"
  start_time <- Sys.time()
  old_options <- options(repos=c(CRAN="https://cloud.r-project.org"),stringsAsFactors=FALSE,warn=1,
                         future.globals.maxSize=16*1024^3)
  old_rng <- RNGkind()
  on.exit({if(requireNamespace("future",quietly=TRUE)) future::plan(future::sequential)
    options(old_options);do.call(RNGkind,as.list(old_rng))},add=TRUE)
  packages <- c("dplyr","tidyr","mice","glmnet","pROC","PRROC","future","future.apply","openxlsx")
  missing_packages <- packages[!vapply(packages,requireNamespace,logical(1),quietly=TRUE)]
  if(length(missing_packages)) stop("Missing R packages: ",paste(missing_packages,collapse=", "),
    ". Install the documented versions used for R2; R4 never installs or upgrades packages.")
  msg <- function(...) cat(format(Sys.time(),"%H:%M:%S")," | ",...,"\n",sep="")
  cpdir <- file.path(out_dir,"Checkpoints"); tabdir <- file.path(out_dir,"Tables"); privdir <- file.path(out_dir,"Private")
  if(restart_checkpoints && dir.exists(cpdir)) unlink(cpdir,recursive=TRUE,force=TRUE)
  for(d in c(cpdir,tabdir,privdir)) dir.create(d,recursive=TRUE,showWarnings=FALSE)
  qc <- data.frame(check=character(),status=character(),detail=character())
  check <- function(label,ok,detail="") {
    pass <- isTRUE(ok)
    qc <<- rbind(qc,data.frame(check=label,status=if(pass)"PASS"else"FAIL",detail=as.character(detail)))
    if(!pass) {write.csv(qc,file.path(out_dir,"R4_QC_partial.csv"),row.names=FALSE,na="");stop(label,": ",detail,call.=FALSE)}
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
  msg("Step 1/7: provenance, original model engine, input alignment")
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
    all(pv[core]==cfg$run_signature$packages[core]),"Do not update R or analysis packages between R2 and R4")
  RNGkind("L'Ecuyer-CMRG",normal.kind="Inversion",sample.kind="Rejection")
  eng <- new.env(parent=globalenv());sys.source(ep,envir=eng)
  original <- cfg$model_specs; primary <- c("M12_L24","M24_L24"); outcome <- cfg$outcome_var; seed <- cfg$seed_main
  check("Engine locked original specifications",identical(eng$model_specs,original)&&identical(names(original),primary)&&
    identical(eng$outcome_var,outcome)&&eng$mice_m==20L&&eng$mice_maxit==10L&&eng$mice_donors==5L&&
    identical(eng$mice_continuous_method,"pmm")&&identical(eng$mice_binary_method,"logreg")&&identical(eng$lambda_choice,"lambda.min"))
  m <- if(run_mode=="final")20L else 2L; maxit <- if(run_mode=="final")10L else 2L
  ni <- if(run_mode=="final")200L else 3L; ne <- if(run_mode=="final")500L else 3L
  workers <- suppressWarnings(as.integer(Sys.getenv("COPD_R4_WORKERS",unset="2")))
  if(length(workers)!=1L||is.na(workers)||!workers%in%c(1L,2L))stop("COPD_R4_WORKERS must be 1 or 2")
  if(workers==2L) future::plan(future::multisession,workers=2L) else future::plan(future::sequential)
  equal_fields <- c("a__m24_hr_median_18_24h","a__m24_spo2_median_18_24h")
  count_fields <- c("a__m24_hr_n_18_24h","a__m24_spo2_n_18_24h","m24_hr_n_12_24h","m24_spo2_n_12_24h")
  source_fields <- unique(c(unlist(original,use.names=FALSE),equal_fields,count_fields))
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
    # Keep only explicit predictor sources, endpoint and cluster; discard A-E audit fields.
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
  # Exact fold vector from R2, independently replayed; equal-width model reuses original 12-h fit.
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
  # No primary fit or completed dataset is needed by new R4 fits.
  rm(r2);invisible(gc())

  msg("Step 2/7: define prespecified sensitivities and verify equal-window data")
  window_rows <- list()
  for(db in c("MIMIC","EICU")) for(v in c("hr","spo2")) {
    d <- if(db=="MIMIC")dm else de
    new <- d[[paste0("a__m24_",v,"_median_18_24h")]]; old <- d[[paste0("m24_",v,"_median_12_24h")]]
    nnew <- d[[paste0("a__m24_",v,"_n_18_24h")]]; nold <- d[[paste0("m24_",v,"_n_12_24h")]]
    expected <- if(db=="MIMIC")if(v=="hr")1006L else 1003L else if(v=="hr")2084L else 2069L
    check(paste(db,v,"equal-window source count/value QC"),sum(is.finite(new))==expected&&all(is.finite(nnew))&&all(is.finite(nold))&&
      all(nnew>=0&nnew<=nold&nnew==floor(nnew))&&all(is.finite(new)==(nnew>0))&&all(is.finite(old)==(nold>0))&&
      !any(is.finite(new)&!is.finite(old)))
    both <- is.finite(new)&is.finite(old)
    window_rows[[length(window_rows)+1L]] <- data.frame(cohort=db,variable=v,n=nrow(d),original_observed=sum(is.finite(old)),
      equal_observed=sum(is.finite(new)),newly_missing=sum(is.finite(old)&!is.finite(new)),both_observed=sum(both),
      median_original=median(old,na.rm=TRUE),q1_original=unname(quantile(old,.25,na.rm=TRUE)),q3_original=unname(quantile(old,.75,na.rm=TRUE)),
      median_equal=median(new,na.rm=TRUE),q1_equal=unname(quantile(new,.25,na.rm=TRUE)),q3_equal=unname(quantile(new,.75,na.rm=TRUE)),
      median_paired_change=median(new[both]-old[both]),median_n_original=median(nold),median_n_equal=median(nnew),
      changed_among_both=sum(abs(new[both]-old[both])>1e-10))
  }
  windows <- rows(window_rows)
  eq <- original[["M24_L24"]]
  eq[match(c("m24_hr_median_12_24h","m24_spo2_median_12_24h"),eq)] <- equal_fields
  specs <- list(EQ24=eq)
  ablate <- list(NoGCS="gcs",NoIMV="imv",NoGCS_IMV=c("gcs","imv"),NoAcidBase=c("ph","pco2"))
  for(a in names(ablate)) for(t in c(12L,24L)) {
    src <- original[[paste0("M",t,"_L24")]]
    drop <- c(gcs=paste0("m",t,"_gcs_last_by_",t,"h"),imv=paste0("imv_status_",t,"h"),
              ph=paste0("m",t,"_ph"),pco2=paste0("m",t,"_pco2"))[ablate[[a]]]
    specs[[paste0(a,t)]] <- src[!src%in%drop]
  }
  pairs <- data.frame(analysis=c("Primary","Equal_window","NoGCS","NoIMV","NoGCS_IMV","NoAcidBase","Complete_case"),
    earlier=c("M12_L24","M12_L24","NoGCS12","NoIMV12","NoGCS_IMV12","NoAcidBase12","CC12"),
    later=c("M24_L24","EQ24","NoGCS24","NoIMV24","NoGCS_IMV24","NoAcidBase24","CC24"),
    role=c("Locked R2 primary","Equal 6-hour HR/SpO2 windows","Original GCS exclusion, harmonized seeds","Additional IMV exclusion",
      "Additional joint GCS/IMV exclusion","Additional pH and PaCO2 exclusion","Original joint complete-case sensitivity"))
  check("Nine new MI model specifications",length(specs)==9L&&identical(as.integer(lengths(specs)),c(10L,9L,9L,9L,9L,8L,8L,8L,8L)))
  check("Equal window changes only two fields",sum(eq!=original$M24_L24)==2L&&identical(setdiff(eq,original$M24_L24),equal_fields))
  for(nm in names(specs)) {
    t <- if(nm=="EQ24"||endsWith(nm,"24"))24L else 12L
    allowed <- if(nm=="EQ24")c(original$M24_L24,equal_fields)else original[[paste0("M",t,"_L24")]]
    check(paste(nm,"predictor whitelist/cutoff"),all(specs[[nm]]%in%allowed)&&!anyDuplicated(specs[[nm]])&&
      all(specs[[nm]]%in%names(dm))&&all(specs[[nm]]%in%names(de))&&!outcome%in%specs[[nm]])
  }
  # Joint CC across both original model predictor sets, not model-specific CC.
  cc_mask <- function(d) Reduce(`&`,lapply(d[unique(unlist(original,use.names=FALSE))],is.finite))
  cm <- cc_mask(dm); ce <- cc_mask(de)
  check("Original joint complete-case membership counts",sum(cm)==965L&&sum(yM[cm])==193L&&sum(ce)==1158L&&sum(yE[ce])==135L)
  all_specs <- c(original,specs,list(CC12=original$M12_L24,CC24=original$M24_L24))
  spec_rows <- rows(lapply(names(all_specs),function(nm)data.frame(model=nm,predictor_order=seq_along(all_specs[[nm]]),predictor=all_specs[[nm]],
    imputation=if(startsWith(nm,"CC"))"None"else"Outcome-excluded model-specific MICE")))
  missing_rows <- rows(lapply(c("MIMIC","EICU"),function(db) {
    d <- if(db=="MIMIC")dm else de; mask <- if(db=="MIMIC")cm else ce
    rows(lapply(names(all_specs),function(nm) {
      z <- if(startsWith(nm,"CC"))d[mask,,drop=FALSE]else d
      v <- all_specs[[nm]]
      data.frame(cohort=db,model=nm,predictor=v,n=nrow(z),missing=vapply(z[v],function(x)sum(!is.finite(x)),integer(1)),
        missing_pct=100*vapply(z[v],function(x)mean(!is.finite(x)),numeric(1)))
    }))
  }))
  signature <- list(version=version,public_release_revision=public_release_revision,mode=run_mode,hash=input_hash,model_specs=specs,original=original,seed=seed,
    m=m,maxit=maxit,ni=ni,ne=ne,R=R.version.string,platform=R.version$platform,RNG=RNGkind(),packages=pv,
    cc="Original CC seeds 1000/100000/110000/200000",fold_schedule="R2 full and grouped folds",mi_schedule="R2 seed + cutoff index")
  sigpath <- file.path(cpdir,"signature.rds");eng$recover_checkpoint(sigpath)
  if(file.exists(sigpath)) check("Checkpoint signature unchanged",identical(readRDS(sigpath),signature),
    "Use a fresh output folder for a new release, or explicitly set COPD_R4_RESTART_CHECKPOINTS=1 to discard old R4 checkpoints; otherwise keep inputs/settings unchanged") else {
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
  write.csv(windows,file.path(tabdir,"EQUAL_WINDOW_QC.csv"),row.names=FALSE)
  write.csv(replay,file.path(tabdir,"BOOTSTRAP_REPLAY.csv"),row.names=FALSE)
  msg("Step 3/7: full-cohort variant MI, ridge, internal/external bootstrap")
  # Create one fresh MI specification from the actual restricted columns. The
  # engine checks observed data unchanged, outcome never imputed or used.
  run_mi <- function(d,v,s,context) {
    x <- eng$run_mice_imputation(df=d,variables=v,outcome=outcome,dataset_name=context,m=m,maxit=maxit,
      seed=s,donors=5L,include_outcome_as_predictor=FALSE,print_flag=FALSE)
    pm <- x$mids$predictorMatrix
    if(!identical(names(x$mids$data),c(outcome,v))||!setequal(colnames(pm),c(outcome,v))||
       !setequal(rownames(pm),c(outcome,v))||any(pm[,outcome]!=0)||any(pm[outcome,]!=0)||length(x$completed)!=m)
      stop(context,": actual MI matrix/column set is not the intended restricted specification")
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
  # Full-cohort fitted model parameters, for future reproducibility; no IDs.
  pars <- function(fit,nm) rows(lapply(seq_along(fit$fits),function(i){
    f <- fit$fits[[i]]; co <- as.matrix(coef(f$cvfit,s=f$selected_lambda));v<-f$predictors
    stopifnot(identical(rownames(co),c("(Intercept)",v)),all(is.finite(co)),all(f$scale>0),is.finite(f$selected_lambda))
    br <- as.numeric(co[-1,1])/as.numeric(f$scale); ar <- co[1,1]-sum(br*f$center)
    data.frame(model=nm,imputation=i,term=c("(Intercept)",v),beta_standardized=as.numeric(co[,1]),
      center=c(NA_real_,as.numeric(f$center)),scale=c(NA_real_,as.numeric(f$scale)),beta_original_units=c(ar,br),lambda=f$selected_lambda)
  }))
  run_variant <- function(nm,v) {
    cutoff_i <- if(nm=="EQ24"||endsWith(nm,"24"))2L else 1L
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
    # uses the original R2 seed schedule for the respective information cutoff.
    iw <- function(i) tryCatch({
      ix <- drawM[[i]]; d <- md[ix,,drop=FALSE];yb <- yM[ix]
      mi <- run_mi(d,v,seed+300000L+i*10L+cutoff_i,paste(nm,"internal",i))
      fitb <- eng$fit_mi_model_set(mi$completed,v,outcome,foldsM[[i]],lambda_choice="lambda.min")
      a <- metric_vec(yb,eng$predict_mi_model_set(fitb,mi$completed)); b <- metric_vec(yM,eng$predict_mi_model_set(fitb,full$completedM))
      list(ok=TRUE,iteration=i,train=a,test=b,logged=if(is.null(mi$logged_events))0L else nrow(mi$logged_events))
    },error=function(e)list(ok=FALSE,iteration=i,error=conditionMessage(e)))
    ew <- function(i) tryCatch({
      ix <- drawE[[i]];d <- ed[ix,,drop=FALSE];yb <- yE[ix]
      mi <- run_mi(d,v,seed+500000L+i*10L+cutoff_i,paste(nm,"external",i))
      a <- metric_vec(yb,eng$predict_mi_model_set(full$fit,mi$completed))
      list(ok=TRUE,iteration=i,metric=a,logged=if(is.null(mi$logged_events))0L else nrow(mi$logged_events))
    },error=function(e)list(ok=FALSE,iteration=i,error=conditionMessage(e)))
    # Save successful batches, retry only failed/missing iterations on rerun.
    ir <- eng$run_checkpointed_batches(seq_len(ni),iw,file.path(cpdir,paste0(nm,"_internal.rds")),10L,workers>1L,paste(nm,"internal"))
    verify_draws <- function(r,n,stage) {
      valid <- length(r)==n&&all(vapply(r,function(x)isTRUE(x$ok),logical(1)))
      if(!valid) {
        bad<-Filter(function(x)!isTRUE(x$ok),r)
        if(length(bad))write.csv(rows(lapply(bad,function(x)data.frame(model=nm,stage=stage,iteration=x$iteration,error=x$error))),
          file.path(out_dir,paste0("R4_FAILED_DRAWS_",nm,"_",stage,".csv")),row.names=FALSE)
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
    write.csv(qc,file.path(out_dir,"R4_QC_partial.csv"),row.names=FALSE)
    invisible(gc())
  }

  msg("Step 4/7: original joint complete-case sensitivity (no MI)")
  # Original submission's CC seeds (separate CC risk set; never compare its
  # draws to full-cohort ablations as if they sampled the same patients).
  cdm <- dm[cm,,drop=FALSE];cde <- de[ce,,drop=FALSE];cyM <- cdm[[outcome]];cyE <- cde[[outcome]]
  cc_specs <- list(CC12=original$M12_L24,CC24=original$M24_L24)
  cfold <- eng$make_stratified_foldid(cyM,k=10L,seed=seed+1000L)
  cfits <- lapply(cc_specs,function(v)eng$fit_mi_model_set(list(cdm),v,outcome,cfold,lambda_choice="lambda.min"))
  cpM <- lapply(cfits,function(f)eng$predict_mi_model_set(f,list(cdm)))
  cpE <- lapply(cfits,function(f)eng$predict_mi_model_set(f,list(cde)))
  capp <- t(vapply(cpM,function(p)metric_vec(cyM,p),numeric(length(metrics))))
  cext <- t(vapply(cpE,function(p)metric_vec(cyE,p),numeric(length(metrics))))
  colnames(capp)<-colnames(cext)<-metrics
  ciw <- function(i) tryCatch({
    set.seed(seed+100000L+i);ix<-sample(seq_along(cyM),length(cyM),replace=TRUE);d<-cdm[ix,,drop=FALSE];yy<-cyM[ix]
    f<-eng$make_grouped_stratified_foldid(yy,ix,k=10L,seed=seed+110000L+i)
    fits<-lapply(cc_specs,function(v)eng$fit_mi_model_set(list(d),v,outcome,f,lambda_choice="lambda.min"))
    train<-t(vapply(fits,function(x)metric_vec(yy,eng$predict_mi_model_set(x,list(d))),numeric(length(metrics))))
    test<-t(vapply(fits,function(x)metric_vec(cyM,eng$predict_mi_model_set(x,list(cdm))),numeric(length(metrics))))
    colnames(train)<-colnames(test)<-metrics
    list(ok=TRUE,iteration=i,optimism=train-test)
  },error=function(e)list(ok=FALSE,iteration=i,error=conditionMessage(e)))
  cecl<-as.character(cde$hospitalid);ceuc<-unique(cecl)
  cew <- function(i) tryCatch({
    set.seed(seed+200000L+i);sc<-sample(ceuc,length(ceuc),replace=TRUE);ix<-unlist(lapply(sc,function(cl)which(cecl==cl)),use.names=FALSE)
    z<-t(vapply(cpE,function(p)metric_vec(cyE[ix],p[ix]),numeric(length(metrics))));colnames(z)<-metrics
    list(ok=TRUE,iteration=i,metric=z)
  },error=function(e)list(ok=FALSE,iteration=i,error=conditionMessage(e)))
  cir<-eng$run_checkpointed_batches(seq_len(ni),ciw,file.path(cpdir,"CC_internal.rds"),20L,workers>1L,"CC internal")
  cer<-eng$run_checkpointed_batches(seq_len(ne),cew,file.path(cpdir,"CC_external.rds"),50L,FALSE,"CC external")
  check("Complete-case all bootstrap draws valid",length(cir)==ni&&length(cer)==ne&&all(vapply(c(cir,cer),function(x)isTRUE(x$ok),logical(1))))
  check("Complete-case bootstrap iteration order",identical(as.integer(vapply(cir,function(x)x$iteration,numeric(1))),seq_len(ni))&&
    identical(as.integer(vapply(cer,function(x)x$iteration,numeric(1))),seq_len(ne)))
  ccres<-setNames(lapply(names(cc_specs),function(nm){
    opt<-do.call(rbind,lapply(cir,function(x)x$optimism[nm,metrics]));ext<-do.call(rbind,lapply(cer,function(x)x$metric[nm,metrics]))
    list(app=capp[nm,metrics],corrected=capp[nm,metrics]-colMeans(opt),ext=cext[nm,metrics],optimism=opt,external=ext,
         pM=cpM[[nm]],pE=cpE[[nm]],parameters=pars(cfits[[nm]],nm))
  }),names(cc_specs))
  check("Complete-case finite estimates and draws",all(vapply(ccres,function(x)all(is.finite(c(x$corrected,x$ext,x$optimism,x$external))),logical(1))))
  eng$save_checkpoint(list(fits=cfits,maskM=cm,maskE=ce),file.path(privdir,"R4_complete_case_fits.rds"))

  msg("Step 5/7: paired absolute performance, gain contrasts and historical checks")
  # All full-cohort variants share R2 draws. Formal R2 values are never changed.
  res <- c(setNames(lapply(primary,function(nm)list(app=app0[nm,metrics],corrected=corr0[nm,metrics],ext=ext0[nm,metrics],
      optimism=i0[seq_len(ni),nm,metrics,drop=FALSE][,1,],external=e0[seq_len(ne),nm,metrics,drop=FALSE][,1,],
      pM=pM[,nm],pE=pE[,nm])),primary),variants,ccres)
  ci <- function(x) c(lower_95CI=eng$quantile_safe(x,.025),upper_95CI=eng$quantile_safe(x,.975))
  scope_n <- function(nm,db) if(startsWith(nm,"CC"))if(db=="MIMIC-IV")length(cyM)else length(cyE)else if(db=="MIMIC-IV")length(yM)else length(yE)
  scope_events <- function(nm,db) if(startsWith(nm,"CC"))if(db=="MIMIC-IV")sum(cyM)else sum(cyE)else if(db=="MIMIC-IV")sum(yM)else sum(yE)
  getpoint <- function(nm,db,mt) if(db=="MIMIC-IV")unname(res[[nm]]$corrected[mt])else unname(res[[nm]]$ext[mt])
  perf <- rows(lapply(names(res),function(nm)rows(lapply(c("MIMIC-IV","eICU-CRD"),function(db)rows(lapply(metrics,function(mt){
    z<-res[[nm]];bounds<-if(db=="eICU-CRD")ci(z$external[,mt])else c(NA_real_,NA_real_)
    if(run_mode=="smoke"&&nm%in%primary&&db=="eICU-CRD")bounds<-ci(e0[,nm,mt])
    data.frame(dataset=db,model=nm,metric=mt,n=scope_n(nm,db),events=scope_events(nm,db),estimate=getpoint(nm,db,mt),
      lower_95CI=unname(bounds[1]),upper_95CI=unname(bounds[2]),bootstrap_n=if(nm%in%primary)if(db=="MIMIC-IV")200L else 500L else if(db=="MIMIC-IV")ni else ne,
      validation=if(db=="MIMIC-IV")"Optimism-corrected point estimate"else"Hospital-cluster percentile CI; frozen MIMIC fit")
  }))))))
  # Sign convention: positive = better later model, including Brier reduction.
  direction <- function(mt)if(mt=="Brier")-1 else 1
  metric_label <- c(AUC="Delta_AUC",AUPRC="Delta_AUPRC",Brier="Brier_reduction",Scaled_Brier="Delta_Scaled_Brier")
  gain <- function(a,b,db,mt) direction(mt)*(getpoint(b,db,mt)-getpoint(a,db,mt))
  gain_draw <- function(a,b,mt) direction(mt)*(res[[b]]$external[,mt]-res[[a]]$external[,mt])
  pairlist<-list();contrastlist<-list();ablationlist<-list()
  for(j in seq_len(nrow(pairs))) for(db in c("MIMIC-IV","eICU-CRD")) for(mt in mainmetrics) {
    a<-pairs$earlier[j];b<-pairs$later[j];an<-pairs$analysis[j];pt<-gain(a,b,db,mt)
    bounds<-if(db=="eICU-CRD")ci(gain_draw(a,b,mt))else c(NA_real_,NA_real_)
    if(run_mode=="smoke"&&an=="Primary"&&db=="eICU-CRD")bounds<-ci(direction(mt)*(e0[,primary[2],mt]-e0[,primary[1],mt]))
    if(db=="MIMIC-IV"&&run_mode=="final") {
      app<-direction(mt)*(res[[b]]$app[mt]-res[[a]]$app[mt]);op<-direction(mt)*(res[[b]]$optimism[,mt]-res[[a]]$optimism[,mt])
      stopifnot(abs(pt-(app-mean(op)))<1e-10)
    }
    pairlist[[length(pairlist)+1L]]<-data.frame(dataset=db,analysis=an,earlier=a,later=b,metric=metric_label[[mt]],
      earlier_estimate=getpoint(a,db,mt),later_estimate=getpoint(b,db,mt),estimate=pt,lower_95CI=unname(bounds[1]),upper_95CI=unname(bounds[2]),
      n=scope_n(b,db),events=scope_events(b,db))
    if(!an%in%c("Primary","Complete_case")) {
      # A difference of paired gains, NOT a fraction of causal contribution.
      dp<-gain(primary[1],primary[2],db,mt)-pt
      cb<-if(db=="eICU-CRD")ci(gain_draw(primary[1],primary[2],mt)-gain_draw(a,b,mt))else c(NA_real_,NA_real_)
      contrastlist[[length(contrastlist)+1L]]<-data.frame(dataset=db,analysis=an,metric=metric_label[[mt]],
        primary_gain=gain(primary[1],primary[2],db,mt),variant_gain=pt,estimate=dp,lower_95CI=unname(cb[1]),upper_95CI=unname(cb[2]),
        interpretation="Positive: smaller 24-vs-12 gain under variant; descriptive contrast, not causal attribution")
      for(k in 1:2) {
        base<-primary[k];alt<-c(a,b)[k];if(identical(base,alt))next
        dpt<-direction(mt)*(getpoint(base,db,mt)-getpoint(alt,db,mt))
        ab<-if(db=="eICU-CRD")ci(direction(mt)*(res[[base]]$external[,mt]-res[[alt]]$external[,mt]))else c(NA_real_,NA_real_)
        ablationlist[[length(ablationlist)+1L]]<-data.frame(dataset=db,analysis=an,cutoff=if(k==1L)12L else 24L,metric=metric_label[[mt]],
          full_model=base,variant_model=alt,estimate=dpt,lower_95CI=unname(ab[1]),upper_95CI=unname(ab[2]),
          interpretation="Positive: original full specification has better performance")
      }
    }
  }
  paired<-rows(pairlist);gain_contrast<-rows(contrastlist);absolute_contrast<-rows(ablationlist)
  check("All performance and contrast estimates finite",all(is.finite(perf$estimate))&&all(is.finite(paired$estimate))&&
    all(is.finite(gain_contrast$estimate))&&all(is.finite(absolute_contrast$estimate)))
  # Verify all primary estimates and formal CIs against actual R2 table.
  z<-perf[perf$model%in%primary,,drop=FALSE]
  old<-r2_original_perf
  ix<-match(paste(z$dataset,z$model,z$metric),paste(old$dataset,old$model,old$metric))
  check("R2 original point estimates and external CIs preserved",!anyNA(ix)&&same_num(z$estimate,old$estimate[ix])&&
    same_num(z$lower_95CI,old$lower_95CI[ix])&&same_num(z$upper_95CI,old$upper_95CI[ix]))
  zz<-paired[paired$analysis=="Primary",,drop=FALSE];ix<-match(paste(zz$dataset,zz$metric),paste(r2_original_inc$dataset,r2_original_inc$metric))
  check("R2 original paired estimates and CIs preserved",!anyNA(ix)&&same_num(zz$estimate,r2_original_inc$estimate[ix])&&
    same_num(zz$lower_95CI,r2_original_inc$lower_95CI[ix])&&same_num(zz$upper_95CI,r2_original_inc$upper_95CI[ix]))
  # Historical S6 point estimates for CC and NoGCS are reference only. NoGCS
  # is now deliberately rerun on the same R2 sampling/folds/MI schedule.
  hist <- data.frame(analysis=rep(c("Complete_case","NoGCS"),each=12),
    dataset=rep(rep(c("MIMIC-IV","eICU-CRD"),each=6),2),cutoff=rep(rep(c(12L,24L),each=3),4),metric=rep(c("AUC","AUPRC","Brier"),8),
    historical=c(.809,.534,.127,.844,.588,.119,.745,.318,.092,.790,.426,.084,.795,.518,.128,.800,.522,.127,.686,.244,.101,.710,.273,.098))
  hist$current <- vapply(seq_len(nrow(hist)),function(j){q<-pairs[pairs$analysis==hist$analysis[j],];getpoint(if(hist$cutoff[j]==12L)q$earlier else q$later,hist$dataset[j],hist$metric[j])},numeric(1))
  hist$difference<-hist$current-hist$historical;hist$rounding_match<-abs(hist$difference)<=.0005+1e-10
  hist$historical_lower <- c(rep(NA_real_,6),.683,.222,.077,.736,.304,.071,rep(NA_real_,6),.638,.189,.089,.665,.206,.086)
  hist$historical_upper <- c(rep(NA_real_,6),.792,.430,.105,.835,.532,.096,rep(NA_real_,6),.739,.319,.112,.754,.354,.108)
  hist_model <- vapply(seq_len(nrow(hist)),function(j){q<-pairs[pairs$analysis==hist$analysis[j],];if(hist$cutoff[j]==12L)q$earlier else q$later},character(1))
  hi <- match(paste(hist$dataset,hist_model,hist$metric),paste(perf$dataset,perf$model,perf$metric));stopifnot(!anyNA(hi))
  hist$current_lower<-perf$lower_95CI[hi];hist$current_upper<-perf$upper_95CI[hi]
  hist$CI_rounding_match<-ifelse(is.na(hist$historical_lower),NA,abs(hist$current_lower-hist$historical_lower)<=.0005+1e-10&abs(hist$current_upper-hist$historical_upper)<=.0005+1e-10)
  hist$note<-ifelse(hist$analysis=="NoGCS","Harmonized R2 seed/fold/draw schedule; not an exact historical replay","Original CC seed schedule; historical rounding comparison, investigate material drift")
  hist_gain<-data.frame(analysis=rep(c("Complete_case","NoGCS"),each=6),dataset=rep(rep(c("MIMIC-IV","eICU-CRD"),each=3),2),
    metric=rep(c("Delta_AUC","Delta_AUPRC","Brier_reduction"),4),historical=c(.0347,.0544,.0078,.0452,.1079,.0079,.0054,.0045,.0008,.0241,.0299,.0033),
    historical_lower=c(rep(NA_real_,3),.0109,.0502,.0042,rep(NA_real_,3),.0023,.0020,.0008),
    historical_upper=c(rep(NA_real_,3),.0820,.1508,.0116,rep(NA_real_,3),.0486,.0603,.0056))
  hx<-match(paste(hist_gain$analysis,hist_gain$dataset,hist_gain$metric),paste(paired$analysis,paired$dataset,paired$metric));stopifnot(!anyNA(hx))
  hist_gain$current<-paired$estimate[hx];hist_gain$current_lower<-paired$lower_95CI[hx];hist_gain$current_upper<-paired$upper_95CI[hx]
  hist_gain$difference<-hist_gain$current-hist_gain$historical
  hist_gain$point_rounding_match<-abs(hist_gain$difference)<=.00005+1e-10
  hist_gain$CI_rounding_match<-ifelse(is.na(hist_gain$historical_lower),NA,abs(hist_gain$current_lower-hist_gain$historical_lower)<=.00005+1e-10&abs(hist_gain$current_upper-hist_gain$historical_upper)<=.00005+1e-10)
  hist_gain$note<-ifelse(hist_gain$analysis=="NoGCS","Harmonized R2 schedule, not exact historical replay","Original CC seed schedule")
  # Differences are reported, never used to force a favorable finding.
  cc_audit <- hist[hist$analysis=="Complete_case",,drop=FALSE]
  cc_gain_audit <- hist_gain[hist_gain$analysis=="Complete_case",,drop=FALSE]
  cc_rounding_ok <- all(cc_audit$rounding_match)&all(cc_audit$CI_rounding_match,na.rm=TRUE)&
    all(cc_gain_audit$point_rounding_match)&all(cc_gain_audit$CI_rounding_match,na.rm=TRUE)
  if(run_mode=="final") {
    qc <- rbind(qc,data.frame(check="Original S6 complete-case rounding reproduction",status=if(cc_rounding_ok)"PASS"else"REVIEW",
      detail="Inspect HISTORICAL_S6 and HISTORICAL_S6_GAIN; never alter results to force old rounded values"))
    if(!cc_rounding_ok)msg("NOTE: CC historical rounding discrepancy; inspect HISTORICAL_S6 before manuscript use")
  }

  msg("Step 6/7: assemble report and private downstream bundle")
  format_ci<-function(x,l,u,d=3L)if(is.finite(l)&&is.finite(u))sprintf(paste0("%.",d,"f (%.",d,"f to %.",d,"f)"),x,l,u)else sprintf(paste0("%.",d,"f"),x)
  wide_perf<-function(metric_set) rows(lapply(c("MIMIC-IV","eICU-CRD"),function(db)rows(lapply(names(res),function(nm){
    q<-perf[perf$dataset==db&perf$model==nm,,drop=FALSE]
    o<-data.frame(dataset=db,model=nm,n=q$n[1],events=q$events[1]);for(mt in metric_set){x<-q[q$metric==mt,,drop=FALSE];stopifnot(nrow(x)==1L);o[[mt]]<-format_ci(x$estimate,x$lower_95CI,x$upper_95CI)};o
  }))))
  perf_table<-wide_perf(mainmetrics);cal_table<-wide_perf(c("O_E_ratio","Calibration_intercept","Calibration_slope","Mean_predicted_risk"))
  paired_table<-paired[,c("dataset","analysis","metric","earlier_estimate","later_estimate","estimate","lower_95CI","upper_95CI","n","events")]
  boot_qc<-rbind(data.frame(model=primary,internal_success=200L,external_success=500L,internal_mi_logged_events=NA_real_,external_mi_logged_events=NA_real_,fits=20L,probabilities_per_patient=400L),
    rows(lapply(variants,function(x)x$bootlog)),data.frame(model=c("CC12","CC24"),internal_success=ni,external_success=ne,internal_mi_logged_events=0,external_mi_logged_events=0,fits=1L,probabilities_per_patient=1L))
  all_params<-rows(lapply(c(variants,ccres),function(x)x$parameters))
  check("All new coefficient sets complete",nrow(all_params)==m*sum(lengths(specs)+1L)+sum(lengths(cc_specs)+1L)&&
    all(is.finite(all_params$beta_standardized))&&all(is.finite(all_params$beta_original_units))&&all(is.finite(all_params$lambda)))
  coef_summary<-rows(lapply(split(all_params,list(all_params$model,all_params$term),drop=TRUE),function(z)data.frame(model=z$model[1],term=z$term[1],
    n_fits=nrow(z),mean_standardized=mean(z$beta_standardized),sd_standardized=if(nrow(z)>1)sd(z$beta_standardized)else NA_real_,
    min_standardized=min(z$beta_standardized),max_standardized=max(z$beta_standardized))))
  optimism_audit<-rows(lapply(names(res),function(nm)data.frame(model=nm,metric=metrics,apparent=as.numeric(res[[nm]]$app[metrics]),
    mean_optimism=as.numeric(res[[nm]]$app[metrics]-res[[nm]]$corrected[metrics]),corrected=as.numeric(res[[nm]]$corrected[metrics]))))
  notes<-data.frame(topic=c("Mode","Common risk set","Primary reuse","Equal windows","NoGCS","NoIMV","Joint ablation","NoAcidBase","Joint CC","MICE","Validation","Uncertainty","Paired replay","Gain contrasts","Historical S6","Privacy"),
    detail=c(if(run_mode=="final")"Formal M20 / 200 / 500"else"SMOKE ONLY - NOT FOR PUBLICATION; R2 full estimates retained, new variants have reduced MI/bootstrap; do not interpret contrasts",
      "Both cutoffs in common 24-h landmark cohort; original outcome unchanged", "R2 12/24 h models, optimism and external bootstrap metrics reused, no refit",
      "12 h original HR/SpO2 window (6,12] h; 24 h uses (18,24] h from A module, all other fields unchanged; original 12-h fit reused",
      "Remove GCS from both regression and imputation; same full cohort and R2 folds/draw schedule",
      "Remove ongoing IMV from both regression and imputation", "Remove GCS and IMV from both regression and imputation",
      "Remove pH and PaCO2 from both regression and imputation; eligibility still requires hypercapnic acidosis",
      "Joint observed predictors across both original models; original CC seed schedule; separate subset, no MI; no full-cohort gain contrast",
      "Separate cohort/cutoff/specification, only included features; observed outcome excluded; PMM5, logistic binary, no outcome imputation; mean of m*m clipped probabilities",
      "Internal patient bootstrap repeats MI, scaling, grouped CV, ridge; tests on original full-cohort completions; external hospital bootstrap repeats MI, frozen MIMIC fit; CC refits internally, fixed external risks",
      "Internal optimism-corrected points only. External percentile CI type 6 conditional on fitted development models, no multiplicity adjustment",
      "Exact R2 seeds, row order, hospital order; all sampled event rates cross-checked. New MI uses same cutoff-specific seed schedule, not identical imputed values",
      "Positive gain attenuation = original 24-vs-12 gain minus variant gain. Differences are predictive sensitivity, not causal contribution; ablations can change imputation and regularization",
      "CC historical rounded values audited; NoGCS harmonized rerun intentionally differs in folds/MI/draw seeds from submitted code; inspect differences without forcing match",
      "Workbook and Tables contain aggregate metrics/parameters. Private and Checkpoints include patient-level predictions/fits/completions; keep local, do not upload"))
  runtime<-data.frame(component=c("version","public_release_revision","mode","R","platform","RNG","R0_MIMIC_MD5","R0_EICU_MD5","R2_bundle_MD5","R2_engine_MD5","m","maxit","internal_B","external_B","workers","elapsed_minutes",packages),
    value=c(version,public_release_revision,run_mode,R.version.string,R.version$platform,paste(RNGkind(),collapse=" / "),input_hash,as.character(c(m,maxit,ni,ne,workers)),
      as.character(as.numeric(difftime(Sys.time(),start_time,units="mins"))),unname(pv)))
  check("All planned model pairs produced",nrow(paired)==7L*2L*4L&&nrow(gain_contrast)==5L*2L*4L&&nrow(perf)==13L*2L*9L)
  mi_matrices<-rows(lapply(variants,function(x)x$mi_matrix));mi_methods<-rows(lapply(variants,function(x)x$mi_methods));mi_events<-rows(lapply(variants,function(x)x$mi_events))
  check("All full-fit MICE matrices exclude outcome",all(mi_matrices$used[mi_matrices$target==outcome|mi_matrices$auxiliary==outcome]==0L))
  cohort_table<-data.frame(dataset=rep(c("MIMIC-IV","eICU-CRD"),each=2),sample=rep(c("Full landmark","Joint complete-case"),2),
    n=c(length(yM),length(cyM),length(yE),length(cyE)),events=c(sum(yM),sum(cyM),sum(yE),sum(cyE)))
  check("R0 and R2 input files unchanged",identical(as.character(tools::md5sum(input_files)),input_hash),
    "An upstream input changed during R4; do not use these results")
  report<-list(QC_CHECKS=qc,COHORTS=cohort_table,MODEL_SPECS=spec_rows,WINDOW_QC=windows,MISSINGNESS=missing_rows,
    PERFORMANCE_TABLE=perf_table,PERFORMANCE_FULL=perf,CALIBRATION_TABLE=cal_table,PAIRED_DIFFERENCES=paired_table,
    GAIN_CONTRASTS=gain_contrast,ABSOLUTE_CONTRASTS=absolute_contrast,BOOTSTRAP_QC=boot_qc,BOOTSTRAP_REPLAY=replay,
    INTERNAL_OPTIMISM=optimism_audit,MODEL_PARAMETERS=all_params,COEFFICIENT_SUMMARY=coef_summary,MI_MATRIX=mi_matrices,MI_METHODS=mi_methods,MI_EVENTS=mi_events,
    HISTORICAL_S6=hist,HISTORICAL_S6_GAIN=hist_gain,RUNTIME=runtime,NOTES=notes)
  private_bundle<-list(configuration=signature,cohort_keys=list(MIMIC=dm[c("subject_id","hadm_id","stay_id")],EICU=de[c("uniquepid","patienthealthsystemstayid","patientunitstayid","hospitalid")]),
    outcomes=list(MIMIC=yM,EICU=yE),cc_masks=list(MIMIC=cm,EICU=ce),model_specs=all_specs,pairs=pairs,results=res,performance=perf,paired=paired,
    gain_contrast=gain_contrast,absolute_contrast=absolute_contrast,internal_indices=drawM,external_indices=drawE,foldid_full=fold,bootstrap_folds=foldsM)
  eng$save_checkpoint(private_bundle,file.path(privdir,"R4_sensitivity_bundle.rds"))
  for(nm in names(report))write.csv(report[[nm]],file.path(tabdir,paste0(nm,".csv")),row.names=FALSE,na="")
  wb<-openxlsx::createWorkbook();header<-openxlsx::createStyle(fgFill="#24415A",fontColour="#FFFFFF",textDecoration="bold",wrapText=TRUE)
  for(nm in names(report)) {
    d<-as.data.frame(report[[nm]],stringsAsFactors=FALSE);stopifnot(!anyDuplicated(names(d)),nchar(nm)<=31L)
    openxlsx::addWorksheet(wb,nm,gridLines=FALSE);openxlsx::writeData(wb,nm,d,headerStyle=header,withFilter=nrow(d)>0L,keepNA=FALSE)
    openxlsx::freezePane(wb,nm,firstRow=TRUE);openxlsx::setRowHeights(wb,nm,rows=1L,heights=30)
    widths<-vapply(seq_along(d),function(j)max(12,min(65,max(c(nchar(names(d)[j])+2,nchar(as.character(d[[j]]))+2),na.rm=TRUE))),numeric(1))
    openxlsx::setColWidths(wb,nm,cols=seq_along(widths),widths=widths)
  }
  outfile<-file.path(out_dir,if(run_mode=="final")"R4_RESULTS.xlsx"else"R4_SMOKE_RESULTS.xlsx")
  openxlsx::saveWorkbook(wb,outfile,overwrite=TRUE);stopifnot(file.exists(outfile),identical(openxlsx::getSheetNames(outfile),names(report)))
  writeLines(capture.output(sessionInfo()),file.path(out_dir,"R4_sessionInfo.txt"))
  msg("Step 7/7: completed, elapsed minutes ",round(as.numeric(difftime(Sys.time(),start_time,units="mins")),2))
  if(run_mode=="final") {
    writeLines(c("R4 COMPUTATION COMPLETE",paste("Version:",version),paste("Public release:",public_release_revision),paste("Completed:",Sys.time()),"Inspect historical S6 audit; do not force agreement.","Keep Private and Checkpoints local."),file.path(out_dir,"R4_COMPLETE.txt"))
    if(cc_rounding_ok) writeLines(c("R4 PASS",paste("Version:",version),paste("QC checks:",nrow(qc)),"All planned new fits and requested bootstrap draws succeeded.",
      "R2 primary values preserved. PASS concerns computation/QC, not clinical or statistical conclusions.","Keep private outputs local; review aggregate outputs before sharing."),file.path(out_dir,"R4_PASS.txt"))
    else writeLines(c("R4 REVIEW",paste("Version:",version),"All new fits and requested draws succeeded; original CC manuscript rounding differs.",
      "Inspect HISTORICAL_S6 and HISTORICAL_S6_GAIN. No forced historical matching. Keep outputs local until reviewed."),file.path(out_dir,"R4_REVIEW.txt"))
  } else writeLines("R4 SMOKE COMPLETE - NOT FOR PUBLICATION",file.path(out_dir,"R4_SMOKE_COMPLETE.txt"))
  print(perf_table,row.names=FALSE);print(paired_table,row.names=FALSE);msg("Report: ",outfile)
  invisible(outfile)
}

tryCatch(r4_main(),error=function(e){
  for(f in c("R4_PASS.txt","R4_REVIEW.txt","R4_COMPLETE.txt","R4_SMOKE_COMPLETE.txt")) {p<-file.path(out_dir,f);if(file.exists(p))unlink(p)}
  writeLines(c("R4 FAILED",paste("Mode:",run_mode),paste("Time:",Sys.time()),conditionMessage(e),
    "Do not use incomplete results. Preserve checkpoints; rerun unchanged to resume.","Inspect R4_FAILED.txt and any failed-draw CSV locally."),file.path(out_dir,"R4_FAILED.txt"))
  stop("R4 failed: ",conditionMessage(e),"\nSee R4_FAILED.txt in ",out_dir,call.=FALSE)
})
