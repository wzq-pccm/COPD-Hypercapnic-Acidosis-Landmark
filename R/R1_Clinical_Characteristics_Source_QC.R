# ============================================================================
# R1_Clinical_Characteristics_Source_QC.R | Public analysis code
# Comparative prognostic performance of later versus earlier clinical information
# in ICU patients with COPD and documented hypercapnic acidosis.
# R1: descriptive analyses and source audits at the common 24-h landmark.
# Run R00 and R0 first, using either the historical or SQL-export input mode.
# Run from the repository root (or set COPD_PROJECT_ROOT explicitly).
# R >= 4.1; openxlsx required. Original R1 run: R 4.6.0, openxlsx 4.2.8.1.
# No automatic package installation. No patient-level data are bundled.
# Input: R0 PASS marker, MIMIC_master.rds, EICU_master.rds, MIMIC_S2.rds,
#        EICU_S2.rds. No source Excel re-merge, imputation or model fitting.
# Output: R1_RESULTS.xlsx (31 aggregate sheets) and R1_PASS.txt / R1_FAILED.txt.
# Keep all outputs private until disclosure review; even aggregate source-category
# counts can be small. The input files are never modified.
# Public changes: project-relative paths, stronger input/pass-marker checks,
# historical race-category QC, and precision-preserving GCS display formatting.
# The original descriptive calculations, subgroup definitions and SMDs are retained.
# Expected counts are validation targets, not values to substitute into data.
# ============================================================================

options(stringsAsFactors=FALSE)
PROJECT_ROOT <- normalizePath(Sys.getenv("COPD_PROJECT_ROOT", unset = "."),
                              winslash = "/", mustWork = TRUE)
results_root <- Sys.getenv("COPD_RESULTS_DIR", unset = file.path(PROJECT_ROOT, "results_private"))
r0_dir <- Sys.getenv("COPD_REVISION_R0_DIR", unset = file.path(results_root, "R0_Data_QC"))
out_dir <- Sys.getenv("COPD_REVISION_R1_DIR", unset = file.path(results_root, "R1_Clinical_QC"))
version <- "R1_DESCRIPTIVE_20261129_v1"
release_revision <- "public_v1"
expected <- list(MIMIC=c(n=1009,p=723,death=201,index=9111,with=3835,without=5276),
                 EICU=c(n=2112,p=1147,death=249,index=9868,with=5695,without=4173))
yvar <- "death_28d_after_landmark"
ids <- list(MIMIC=c("subject_id","hadm_id","stay_id"),
 EICU=c("uniquepid","patienthealthsystemstayid","patientunitstayid"))
model12 <- c("age","female","m12_ph","m12_pco2","m12_hr_median_6_12h",
 "m12_rr_last_by_12h","m12_spo2_median_6_12h","m12_gcs_last_by_12h","m12_bun_last_by_12h","imv_status_12h")
model24 <- c("age","female","m24_ph","m24_pco2","m24_hr_median_12_24h",
 "m24_rr_last_by_24h","m24_spo2_median_12_24h","m24_gcs_last_by_24h","m24_bun_last_by_24h","imv_status_24h")
model_label <- c("Age, years","Female sex","Paired pH","Paired PaCO2, mmHg","HR median, beats/min",
 "Latest RR, breaths/min","SpO2 median, %","Latest GCS","Latest BUN, mg/dL","IMV at cutoff")

main <- function() {
 dir.create(out_dir,recursive=TRUE,showWarnings=FALSE)
 if(!dir.exists(out_dir)) stop("Cannot create R1 output directory")
 pass <- file.path(out_dir,"R1_PASS.txt"); fail <- file.path(out_dir,"R1_FAILED.txt")
 target <- file.path(out_dir,"R1_RESULTS.xlsx")
 if(file.exists(pass)) unlink(pass)
 if(file.exists(pass)) stop("Cannot remove stale R1_PASS.txt")
 if(file.exists(fail)) unlink(fail)
 qc <- list(); sheets <- list()
 check <- function(scope,test,ok,observed,expect) {
   qc[[length(qc)+1L]] <<- data.frame(scope=scope,test=test,
     observed=paste(observed,collapse="; "),expected=paste(expect,collapse="; "),
     status=if(isTRUE(ok)) "PASS" else "FAIL")
   if(!isTRUE(ok)) stop(scope,": ",test,"; observed=",paste(observed,collapse="; "),
                        "; expected=",paste(expect,collapse="; "),call.=FALSE)
 }
 eq <- function(scope,test,a,b) check(scope,test,isTRUE(all.equal(unname(a),unname(b),check.attributes=FALSE)),a,b)
 get <- function(d,n) {
   if(length(n)!=1L || !n %in% names(d)) stop("Required column absent: ",n,call.=FALSE)
   d[[n]]
 }
 num <- function(x) {
   if(is.factor(x)) x <- as.character(x)
   if(is.logical(x)) return(as.numeric(x))
   z <- suppressWarnings(as.numeric(x))
   if(any(!is.na(x)&(!is.finite(z)))) stop("Invalid numeric value: ",paste(head(unique(x[!is.na(x)&!is.finite(z)]),4),collapse=" | "),call.=FALSE)
   z
 }
 nget <- function(d,n) num(get(d,n))
 binary <- function(x) {x <- num(x); if(any(!is.na(x)&!x%in%c(0,1))) stop("Non-binary input"); x}
 bget <- function(d,n) binary(get(d,n))
 cnt <- function(x) sum(binary(x)==1,na.rm=TRUE)
 pct <- function(k,n) if(n>0) 100*k/n else NA_real_
 # For GCS summaries (digits=NULL), retain half/quarter-point quantiles and
 # suppress unnecessary trailing zeros. Individual GCS values remain unchanged.
 fmt <- function(x,digits=1L) {
   if(length(x)!=1L||!is.finite(x)) return("NA")
   if(is.null(digits)) return(sub("\\.$","",sub("0+$","",formatC(x,format="f",digits=2L))))
   formatC(x,format="f",digits=digits)
 }
 desc <- function(x,kind="continuous",digits=1L) {
   z <- if(kind=="binary") binary(x) else num(x)
   n <- length(z); a <- z[!is.na(z)]; no <- length(a)
   q <- if(no) as.numeric(quantile(a,c(.25,.5,.75),type=7,names=FALSE)) else rep(NA_real_,3)
   k <- if(kind=="binary") sum(a==1) else NA_integer_
   disp <- if(!no) "NA" else if(kind=="binary") sprintf("%d (%.1f%%)",k,pct(k,no)) else
      paste0(fmt(q[2],digits)," (",fmt(q[1],digits),"-",fmt(q[3],digits),")")
   list(display=disp,n_total=n,n_observed=no,n_missing=n-no,missing_pct=pct(n-no,n),
      positive=k,positive_pct=pct(k,no),median=if(kind=="continuous")q[2] else NA_real_,
      q1=if(kind=="continuous")q[1] else NA_real_,q3=if(kind=="continuous")q[3] else NA_real_)
 }
 smd <- function(x,y,kind="continuous") {
   x <- if(kind=="binary") binary(x) else num(x); y <- if(kind=="binary") binary(y) else num(y)
   a <- x[!is.na(x)]; b <- y[!is.na(y)]; if(!length(a)||!length(b)) return(NA_real_)
   if(kind=="binary") {p <- mean(a); q <- mean(b); den <- sqrt((p*(1-p)+q*(1-q))/2)} else {
     if(length(a)<2||length(b)<2) return(NA_real_); p <- mean(a); q <- mean(b); den <- sqrt((var(a)+var(b))/2)
   }
   if(!is.finite(den)||den==0) return(if(p==q)0 else NA_real_)
   abs(p-q)/den
 }
 smd_counts <- function(a,n,b,m) {
   if(any(!is.finite(c(a,n,b,m)))||n<=0||m<=0||a<0||a>n||b<0||b>m) stop("Invalid aggregate binary denominator")
   p <- a/n; q <- b/m; den <- sqrt((p*(1-p)+q*(1-q))/2)
   if(den==0) return(if(p==q)0 else NA_real_); abs(p-q)/den
 }
 comp <- function(label,x,y,kind="continuous",digits=1L,field="",note="") {
   a <- desc(x,kind,digits); b <- desc(y,kind,digits)
   data.frame(characteristic=label,field=field,group_A=a$display,group_B=b$display,
     A_total=a$n_total,A_observed=a$n_observed,A_missing=a$n_missing,
     B_total=b$n_total,B_observed=b$n_observed,B_missing=b$n_missing,
     A_positive=a$positive,B_positive=b$positive,absolute_SMD=smd(x,y,kind),note=note)
 }
 agg_comp <- function(label,a,n,b,m,field,note="") {
   data.frame(characteristic=label,field=field,group_A=sprintf("%d (%.1f%%)",a,pct(a,n)),
      group_B=sprintf("%d (%.1f%%)",b,pct(b,m)),A_total=n,A_observed=n,A_missing=0,
      B_total=m,B_observed=m,B_missing=0,A_positive=a,B_positive=b,
      absolute_SMD=smd_counts(a,n,b,m),note=note)
 }
 row_desc <- function(db,section,h,label,x,kind="binary",digits=1L,field="",denominator="All cohort patients") {
   a <- desc(x,kind,digits)
   data.frame(cohort=db,section=section,cutoff_h=h,characteristic=label,field=field,denominator=denominator,
     display=a$display,n_total=a$n_total,n_observed=a$n_observed,n_missing=a$n_missing,missing_pct=a$missing_pct,
     positive_n=a$positive,positive_pct=a$positive_pct,median=a$median,q1=a$q1,q3=a$q3)
 }
 bind <- function(x) {if(!length(x)) stop("Empty result list"); z<-do.call(rbind,x);rownames(z)<-NULL;z}
 lev <- c("Asian","Black","Hispanic/Latino","White","Other/Unknown")
 race_map <- function(x) {
   z <- toupper(trimws(as.character(x))); z[is.na(z)] <- ""
   a <- rep("Other/Unknown",length(z))
   a[grepl("^(ASIAN)([ /-]|$)",z)] <- "Asian"
   a[grepl("^(BLACK)([ /-]|$)",z)|z=="AFRICAN AMERICAN"] <- "Black"
   a[grepl("^(HISPANIC|LATINO)([ /-]|$)",z)] <- "Hispanic/Latino"
   a[grepl("^(WHITE)([ /-]|$)",z)|z=="CAUCASIAN"] <- "White"
   factor(a,levels=lev)
 }
 race_smd <- function(x,y) {
   a<-as.numeric(table(factor(x,levels=lev)))/length(x); b<-as.numeric(table(factor(y,levels=lev)))/length(y)
   a<-a[-length(a)];b<-b[-length(b)]; C<-(diag(a)-tcrossprod(a)+diag(b)-tcrossprod(b))/2
   ev<-eigen(C,symmetric=TRUE);tol<-max(abs(ev$values))*1e-10
   inv<-rep(0,length(ev$values));ok<-ev$values>tol;inv[ok]<-1/ev$values[ok]
   delta<-a-b;sqrt(max(0,as.numeric(t(delta)%*%ev$vectors%*%diag(inv)%*%t(ev$vectors)%*%delta)))
 }
 cat_desc <- function(db,section,h,x,y) {
   z<-as.character(x);z[is.na(z)|!nzchar(z)]<-"[Missing]"; yy<-binary(y)
   bind(lapply(sort(unique(z)),function(a) {
     sel<-z==a; n<-sum(sel); k<-sum(yy[sel]==1,na.rm=TRUE);obs<-sum(!is.na(yy[sel]))
     data.frame(cohort=db,section=section,cutoff_h=h,category=a,n=n,cohort_N=length(z),
      pct_of_cohort=pct(n,length(z)),outcome_observed_n=obs,deaths=k,death_pct=pct(k,obs))
   }))
 }
 parse_time <- function(x) {
   # Original MIMIC SQL export is a timezone-naive datetime string; use UTC for differences only.
   z<-as.character(x); t<-as.POSIXct(z,format="%Y-%m-%d %H:%M:%OS",tz="UTC")
   if(any(!is.na(z)&is.na(t))) stop("Unparseable MIMIC timestamp")
   t
 }
 save_report <- function() {
   if(!requireNamespace("openxlsx",quietly=TRUE)) stop("Install openxlsx, already used by R0")
   wb<-openxlsx::createWorkbook();header<-openxlsx::createStyle(fontColour="#FFFFFF",fgFill="#234C64",textDecoration="bold",wrapText=TRUE,valign="center")
   ss<-c(list(QC_CHECKS=bind(qc)),sheets)
   for(nm in names(ss)) {
     z<-ss[[nm]]; if(!is.data.frame(z)||!ncol(z))stop("Invalid output sheet: ",nm)
     openxlsx::addWorksheet(wb,nm,gridLines=FALSE)
     openxlsx::writeData(wb,nm,z,headerStyle=header,withFilter=nrow(z)>0,keepNA=FALSE)
     openxlsx::freezePane(wb,nm,firstRow=TRUE,firstCol=TRUE)
     widths<-vapply(names(z),function(a) if(a%in%c("note","definition","value","field","characteristic","test","category","metric","interpretation")) 44 else if(grepl("display|group_[AB]|source|denominator|section",a)) 28 else 17,numeric(1))
     openxlsx::setColWidths(wb,nm,cols=seq_along(widths),widths=widths)
     openxlsx::setRowHeights(wb,nm,rows=1,heights=34)
     if(nrow(z)>0) {
       jj<-which(vapply(z,is.numeric,logical(1)) & grepl("pct|SMD|median|q1|q3|days|delta",names(z)))
       if(length(jj))openxlsx::addStyle(wb,nm,openxlsx::createStyle(numFmt="0.000"),rows=2:(nrow(z)+1),cols=jj,gridExpand=TRUE,stack=TRUE)
     }
   }
   tmp<-tempfile("R1_",tmpdir=out_dir,fileext=".xlsx");on.exit(unlink(tmp),add=TRUE)
   openxlsx::saveWorkbook(wb,tmp,overwrite=TRUE)
   if(!file.copy(tmp,target,overwrite=TRUE))stop("Cannot write R1_RESULTS.xlsx; close Excel if open")
   if(!identical(openxlsx::getSheetNames(target),names(ss)))stop("Workbook sheet verification failed")
 }
 tryCatch({
   if(!requireNamespace("openxlsx",quietly=TRUE)) stop("Required package openxlsx is not installed. Install it in your local R environment before running R1.",call.=FALSE)
   check("R0","R0 PASS marker",file.exists(file.path(r0_dir,"R0_PASS.txt")),file.exists(file.path(r0_dir,"R0_PASS.txt")),TRUE)
   check("R0","no failure marker",!file.exists(file.path(r0_dir,"R0_FAILED.txt")),file.exists(file.path(r0_dir,"R0_FAILED.txt")),FALSE)
   marker<-readLines(file.path(r0_dir,"R0_PASS.txt"),warn=FALSE)
   check("R0","valid PASS marker first line",length(marker)>0L && identical(marker[[1L]],"R0 PASS"),
         if(length(marker)) marker[[1L]] else "empty marker","R0 PASS")
   check("R0","expected R0 version",any(grepl("R0_FINAL_SCHEMA_20261129_v1",marker,fixed=TRUE)),paste(marker[1:min(2,length(marker))],collapse=" | "),"R0_FINAL_SCHEMA_20261129_v1")
   snapshot_files<-file.path(r0_dir,c("R0_PASS.txt","MIMIC_master.rds","MIMIC_S2.rds","EICU_master.rds","EICU_S2.rds"))
   snapshot_hashes<-tools::md5sum(snapshot_files)
   check("R0","complete readable input snapshot",!anyNA(snapshot_hashes),sum(!is.na(snapshot_hashes)),length(snapshot_files))
   masters<-up<-list();inputs<-list()
   for(db in names(expected)) {
     ex<-expected[[db]]; paths<-file.path(r0_dir,paste0(db,c("_master.rds","_S2.rds")))
     check(db,"RDS files exist",all(file.exists(paths)),file.exists(paths),c(TRUE,TRUE))
     d<-readRDS(paths[1]);s<-readRDS(paths[2]);
     check(db,"R0 object version and cohort",identical(attr(d,"R0_version"),"R0_FINAL_SCHEMA_20261129_v1")&&identical(attr(d,"cohort"),db)&&identical(s$version,"R0_FINAL_SCHEMA_20261129_v1")&&identical(s$cohort,db),paste(attr(d,"R0_version"),attr(d,"cohort"),s$version,s$cohort),paste("R0_FINAL_SCHEMA_20261129_v1",db,"R0_FINAL_SCHEMA_20261129_v1",db))
     eq(db,"master rows",nrow(d),ex["n"]);eq(db,"master columns",ncol(d),ex["p"])
     eq(db,"duplicate columns",anyDuplicated(names(d)),0)
     key<-function(a) do.call(paste,c(a[ids[[db]]],sep="|"))
     for(a in list(d,s$original)) {eq(db,"missing ID",sum(is.na(a[ids[[db]]])),0);eq(db,"duplicate three-part key",anyDuplicated(key(a)),0)}
     yy<-bget(d,yvar);eq(db,"missing outcome",sum(is.na(yy)),0);eq(db,"primary deaths",cnt(yy),ex["death"])
     check(db,"model whitelist",identical(attr(d,"model_specs")$M12_L24,model12)&&identical(attr(d,"model_specs")$M24_L24,model24),"R0 model specs","original model specs")
     eq(db,"S2 rows",nrow(s$original),ex["index"]);eq(db,"flow summary rows",nrow(s$flow_summary),1);eq(db,"therapy summary rows",nrow(s$therapy_summary),1)
     grp<-bget(s$original,s$group_column);eq(db,"missing S2 group",sum(is.na(grp)),0);eq(db,"with BG",cnt(grp),ex["with"]);eq(db,"without BG",sum(grp==0),ex["without"])
     mm<-match(key(d),key(s$original));eq(db,"master not in S2",sum(is.na(mm)),0);eq(db,"master in no-BG group",sum(grp[mm]!=1),0)
     for(v in c(model12,model24)) nget(d,v)
     # Critical original-vs-added duplicate values must remain identical.
     for(h in c(12,24)) {
       for(pair in list(c(paste0("gcs_last_",h,"h"),paste0("d__gcs_last_",h,"h")),c(paste0("imv_status_",h,"h"),paste0("e__imv_status_",h,"h"))))
         eq(db,paste("original/additional",pair[1]),nget(d,pair[1]),nget(d,pair[2]))
     }
     locked<-if(db=="MIMIC")c(36,439,136,439,503,382,1003,1006,914,939,615) else c(195,315,736,252,520,453,1452,1542,991,1029,943)
     observed<-c(cnt(bget(d,"niv_any_0_6h")),cnt(bget(d,"vasopressor_any_0_6h")),cnt(bget(d,"e__niv_documented_evidence_any_0_6h")),cnt(bget(d,"e__vaso_documented_evidence_any_0_6h")),cnt(bget(d,"imv_status_12h")),cnt(bget(d,"imv_status_24h")),sum(!is.na(nget(d,"gcs_last_12h"))),sum(!is.na(nget(d,"gcs_last_24h"))),cnt(bget(d,"e__lactate_available_m6_12h")),cnt(bget(d,"e__lactate_available_m6_24h")),cnt(bget(d,"new_paired_bg_available_12_24h")))
     eq(db,"locked NIV/vaso/IMV/GCS/lactate/newBG counts",observed,locked)
     masters[[db]]<-d;up[[db]]<-s;inputs[[db]]<-data.frame(cohort=db,file=basename(paths),md5=unname(tools::md5sum(paths)),bytes=file.info(paths)$size)
   }
   sheets$INPUTS<-bind(inputs);M<-masters$MIMIC;E<-masters$EICU
   # TABLE 1: original display + revised treatment documentation rows. Race mapping as original R.
   t1<-list(); add1<-function(label,field,kind="continuous",digits=1L,note="") {
      t1[[length(t1)+1L]]<<-comp(label,get(M,field),get(E,field),kind,digits,field,note)
   }
   add1("Age, years","age");add1("Female sex, n (%)","female","binary")
   rm<-race_map(M$race);re<-race_map(E$race)
   # The public SQL-05 scripts now select the exact index landmark stay.
   # Check the historical race distributions; a mismatch requires source review,
   # not replacement of counts. Passing this aggregate check does not establish
   # patient-by-patient agreement with the historical demographic data.
   eq("MIMIC","historical race category counts",as.numeric(table(rm)),c(13,41,20,566,369))
   eq("EICU","historical race category counts",as.numeric(table(re)),c(10,171,63,1511,357))
   z<-comp("Race/ethnicity, overall",as.numeric(rm),as.numeric(re),field="race",note="Original five-category mapping; generalized categorical SMD")
   z$group_A<-"";z$group_B<-"";z$absolute_SMD<-race_smd(rm,re);t1[[length(t1)+1L]]<-z
   for(l in lev) {z<-comp(l,as.numeric(rm==l),as.numeric(re==l),"binary",field="race");z$absolute_SMD<-NA_real_;t1[[length(t1)+1L]]<-z}
   add1("Charlson Comorbidity Index (age-inclusive)","CCI",digits=0,note="Original age-inclusive CCI; cross-database equivalence not established")
   add1("Eligibility pH","eligibility_ph",digits=2);add1("Eligibility PaCO2, mmHg","eligibility_pco2")
   for(h in c(12,24)) {add1(paste0("Latest paired pH by ",h," h"),paste0("m",h,"_ph"),digits=2);add1(paste0("Latest paired PaCO2 by ",h," h, mmHg"),paste0("m",h,"_pco2"))}
   for(i in 5:10) add1(paste0(model_label[i]," at/by 24 h"),model24[i],if(i==10)"binary" else "continuous",if(i==8)NULL else 1)
   add1("Documented NIV-related evidence, 0-6 h","e__niv_documented_evidence_any_0_6h","binary",note="MIMIC raw/upstream/derived union; eICU specific chart/treatment documentation union; NOT actual treatment rate")
   add1("Documented vasopressor evidence, 0-6 h","e__vaso_documented_evidence_any_0_6h","binary",note="MIMIC derived positive infusion; eICU eligible systemic orders or positive infusion evidence; not harmonized actual administration")
   add1("28-day post-landmark in-hospital mortality",yvar,"binary")
   sheets$TABLE1_REVISED<-bind(t1)
   sheets$TABLE1_TREATMENT_AUDIT<-bind(list(comp("Original NIV, 0-6 h",M$niv_any_0_6h,E$niv_any_0_6h,"binary",field="niv_any_0_6h",note="Legacy; audit only"),comp("Original vasopressor, 0-6 h",M$vasopressor_any_0_6h,E$vasopressor_any_0_6h,"binary",field="vasopressor_any_0_6h",note="Legacy; eICU included lidocaine codes"),sheets$TABLE1_REVISED[grepl("Documented",sheets$TABLE1_REVISED$characteristic),]))
   # S2: original patient-level summaries + corrected group-level count rows; no pseudo individual flags.
   for(db in names(up)) {
     s<-up[[db]];d<-s$original;g<-bget(d,s$group_column);t<-s$therapy_summary;n1<-sum(g==1);n0<-sum(g==0)
     a<-list();add2<-function(l,v,k="continuous",dig=0,note="") {x<-get(d,v);a[[length(a)+1L]]<<-comp(l,x[g==1],x[g==0],k,dig,v,note)}
     add2("Age, years","age");add2("Female sex","female","binary")
     add2("Median HR, 0-6 h","hr_median_0_6h");add2("Latest RR, 0-6 h","rr_last_0_6h");add2("Median SpO2, 0-6 h","spo2_median_0_6h")
     add2("Latest GCS, 0-6 h",if(db=="MIMIC")"gcs_last_complete_0_6h" else "gcs_last_0_6h",dig=NULL)
     add2("Latest BUN, -6 to +6 h","bun_last_m6_to_p6h");add2("IMV at 6 h","imv_status_6h","binary",note="Percent among observed; eICU has missing 6-h status")
     agg<-function(l,stem,note="") {k1<-nget(t,paste0("s2_with_bg_",stem));k0<-nget(t,paste0("s2_without_bg_",stem));a[[length(a)+1L]]<<-agg_comp(l,k1,n1,k0,n0,stem,note)}
     agg("Documented NIV-related evidence, 0-6 h","niv_documented_evidence_any_n","Revised aggregate; full group denominator")
     agg("Documented vasopressor evidence, 0-6 h","vaso_documented_evidence_any_n","Revised aggregate; full group denominator")
     add2("ICU mortality","icu_mortality","binary");add2("In-hospital mortality","hospital_mortality","binary");add2("ICU LOS, days","icu_los_days",dig=1);add2("Hospital LOS, days","hospital_los_days",dig=1)
     sheets[[paste0("S2_",db)]]<-bind(a)
     eq(db,"S2 revised NIV counts",c(nget(t,"s2_with_bg_niv_documented_evidence_any_n"),nget(t,"s2_without_bg_niv_documented_evidence_any_n")),if(db=="MIMIC")c(312,377) else c(1648,584))
     eq(db,"S2 revised vaso counts",c(nget(t,"s2_with_bg_vaso_documented_evidence_any_n"),nget(t,"s2_without_bg_vaso_documented_evidence_any_n")),if(db=="MIMIC")c(1487,645) else c(649,224))
     a<-list();add2("Legacy NIV, 0-6 h","niv_any_0_6h","binary");add2("Legacy vasopressor, 0-6 h","vasopressor_any_0_6h","binary")
     for(v in c("niv","vaso")) {
       legacy<-if(v=="niv")"niv_any_0_6h" else "vasopressor_any_0_6h";stem<-paste0(v,"_legacy_any_n")
       eq(db,paste("S2",v,"legacy count, with BG"),cnt(bget(d,legacy)[g==1]),nget(t,paste0("s2_with_bg_",stem)))
       eq(db,paste("S2",v,"legacy count, without BG"),cnt(bget(d,legacy)[g==0]),nget(t,paste0("s2_without_bg_",stem)))
     }
     if(db=="MIMIC") {
       agg("Raw NIV core evidence","niv_raw_core_any_n");agg("Upstream NIV evidence","niv_upstream_core_any_n")
       agg("Raw positive pressor rate","vaso_raw_positive_any_n");agg("Strict infusion proxy","vaso_raw_infusion_any_n")
     } else {
       agg("Specific unconflicted chart NIV evidence","niv_specific_chart_unconflicted_any_n");agg("Structured NIV treatment documentation","niv_treatment_validated_any_n")
       agg("Eligible systemic pressor order","vaso_systemic_order_any_n");agg("Positive infusion evidence","vaso_infusion_positive_any_n");agg("Positive drug-rate evidence","vaso_infusion_positive_drugrate_any_n")
     }
     sheets[[paste0("S2_AUDIT_",db)]]<-bind(a)
   }
   # Figure 1: counts recalculated from the ONE-ROW R0 flow summaries, not summed over master.
   flow<-list();flowraw<-list()
   for(db in names(up)) {
     t<-up[[db]]$flow_summary; f<-function(v)nget(t,paste0("flow_",v));n<-expected[[db]]["n"]
     ar<-f("n_adult_copd_icu");idx<-f("n_index");bg<-f(if(db=="MIMIC")"n_complete_early_art_pair" else "n_complete_early_bg_pair");acid<-f("n_hypercapnic_acidosis");fin<-f("n_final")
     exc<-c(f("n_death_by24_exclusive"),f(if(db=="MIMIC")"n_hosp_discharge_by24_exclusive" else "n_hosp_exit_by24_exclusive"),f(if(db=="MIMIC")"n_icu_discharge_by24_exclusive" else "n_icu_exit_by24_exclusive"))
     other<-if(db=="MIMIC")f("n_missing_admission") else f("n_missing_icu_offset_exclusive")+f("n_other_failure_exclusive")
     eq(db,"flow closure",acid-fin,sum(exc)+other);eq(db,"final flow N",fin,n);eq(db,"flow balance",f("l24_reason_balance"),0)
     eq(db,"index flow closure",ar-idx,f("n_nonindex_stays"));eq(db,"pair flow closure",bg-acid,f("n_nearest_pair_not_acidotic"))
     if(db=="MIMIC")eq(db,"exclusive death/hospital/ICU counts",exc,c(52,2,65)) else eq(db,"exclusive death/hospital/ICU counts",exc,c(46,36,310))
     flow[[db]]<-data.frame(cohort=db,stage=c("Adult COPD-related ICU stays","Non-index stays excluded","Index cohort","No complete early paired BG","Complete early paired BG","Nearest pair not acidotic","Hypercapnic acidosis","Death by landmark, exclusive","Hospital exit by landmark, exclusive","ICU exit by landmark, exclusive","Other/missing exclusion","Total excluded at landmark","Final common 24-h landmark cohort","28-day post-landmark in-hospital deaths"),n=c(ar,ar-idx,idx,idx-bg,bg,bg-acid,acid,exc,other,acid-fin,fin,f("n_28d_deaths")))
     flowraw[[db]]<-data.frame(cohort=db,field=names(t),value=vapply(t,function(x)as.character(x[1]),character(1)))
   }
   sheets$FIGURE1_FLOW<-bind(flow);sheets$FLOW_RAW_QC<-bind(flowraw)
   ef<-up$EICU$flow_summary;mf<-up$MIMIC$flow_summary
   efv<-function(x)nget(ef,paste0("flow_",x));mfv<-function(x)nget(mf,paste0("flow_",x))
   raw_e<-c(efv("n_death_by24_raw"),efv("n_hosp_nondeath_exit_by24_raw"),efv("n_icu_nondeath_exit_by24_raw"))
   ol<-c(efv("n_death_hosp_nondeath_overlap"),efv("n_death_icu_nondeath_overlap"),efv("n_hosp_icu_nondeath_overlap"));triple<-efv("n_all_three_nondeath_overlap")
   eq("EICU","raw event union via inclusion-exclusion",sum(raw_e)-sum(ol)+triple,efv("n_excluded_l24"))
   sheets$FLOW_OVERLAP<-data.frame(cohort=c(rep("EICU",15),rep("MIMIC",5)),
     metric=c("Original figure death","Original figure hospital discharge","Original figure ICU discharge","Original figure sum","Actual excluded","Original discrepancy","Audited raw death (ICU or hospital)","Audited raw nondeath hospital exit","Audited raw nondeath ICU exit","Raw death/hospital overlap","Raw death/ICU overlap","Raw hospital/ICU overlap","Raw triple overlap","Raw union after inclusion-exclusion","Exclusive count sum","Raw death","Raw hospital discharge","Raw ICU discharge","Any two or more exclusion conditions","Actual excluded"),
     n=c(44,38,312,44+38+312,efv("n_excluded_l24"),44+38+312-efv("n_excluded_l24"),raw_e,ol,triple,sum(raw_e)-sum(ol)+triple,efv("n_death_by24_exclusive")+efv("n_hosp_exit_by24_exclusive")+efv("n_icu_exit_by24_exclusive"),mfv("n_death_by24_raw"),mfv("n_hosp_discharge_by24_raw"),mfv("n_icu_discharge_by24_raw"),mfv("n_overlapping_l24_failures"),mfv("n_any_l24_failure")))
   # Model descriptors + paired observed changes. No imputation here.
   pred<-change<-bgdetail<-gcs<-gcs_patterns<-diagnosis<-dxcat<-dxgroups<-therapy<-txcross<-imvaudit<-sedation<-lactate<-outcome<-treatment_cross<-list()
   for(db in names(masters)) {
     d<-masters[[db]];yy<-bget(d,yvar);N<-nrow(d)
     for(i in seq_along(model12)) {
       v12<-nget(d,model12[i]);v24<-nget(d,model24[i]);kind<-if(i%in%c(2,10))"binary" else "continuous";dig<-if(i==3)2 else if(i==8)NULL else 1
       for(h in c(12,24)) {v<-if(h==12)v12 else v24;f<-if(h==12)model12[i] else model24[i];pred[[length(pred)+1L]]<-row_desc(db,"Original model predictors",h,model_label[i],v,kind,dig,f)}
       if(i>2) {
         ok<-!is.na(v12)&!is.na(v24);delta<-v24[ok]-v12[ok];q<-desc(delta,"continuous",dig)
         change[[length(change)+1L]]<-data.frame(cohort=db,predictor=model_label[i],paired_n=sum(ok),cohort_N=N,newly_observed=sum(is.na(v12)&!is.na(v24)),lost_observation=sum(!is.na(v12)&is.na(v24)),delta_median=q$median,delta_q1=q$q1,delta_q3=q$q3,increase_n=sum(delta>0),same_n=sum(delta==0),decrease_n=sum(delta<0))
       }
     }
     add_desc<-function(section,h,label,field,kind="binary",dig=1,sel=rep(TRUE,N),den="All cohort patients")row_desc(db,section,h,label,get(d,field)[sel],kind,dig,field,den)
     for(h in c(12,24)) {
       ht<-paste0(h,"h"); g<-nget(d,paste0("gcs_last_",ht));obs<-!is.na(g); im<-bget(d,paste0("d__imv_at_gcs_",ht))
       for(v in c("paired_bg_n_by_","hours_since_latest_paired_bg_at_")) bgdetail[[length(bgdetail)+1L]]<-add_desc("Blood gas process",h,v,paste0(v,ht),"continuous")
       for(v in c(paste0("any_post_icu_paired_bg_by_",ht),paste0("m",h,"_bg_same_as_eligibility_bg"))) bgdetail[[length(bgdetail)+1L]]<-add_desc("Blood gas process",h,v,v)
       for(v in c("gcs_source_",if(db=="MIMIC")"gcs_availability_" else "gcs_availability_qc_")) gcs_patterns[[length(gcs_patterns)+1L]]<-cat_desc(db,v,h,get(d,paste0("d__",v,ht)),yy)
       gcs[[length(gcs)+1L]]<-row_desc(db,"GCS availability",h,"Observed GCS",as.numeric(obs),field=paste0("gcs_last_",ht))
       gcs[[length(gcs)+1L]]<-add_desc("GCS recency",h,"Hours since selected GCS",paste0("d__gcs_age_hours_",ht),"continuous",sel=obs,den="Observed GCS")
       vfield<-if(db=="MIMIC")paste0("d__gcs_verbal_used_",ht) else paste0("d__gcs_verbal_at_offset_",ht)
       v<-nget(d,vfield);known<-obs&!is.na(v)
       gcs[[length(gcs)+1L]]<-row_desc(db,"Verbal",h,"Verbal component observed",as.numeric(!is.na(v[obs])),field=vfield,denominator="Observed GCS")
       gcs[[length(gcs)+1L]]<-row_desc(db,"Verbal",h,"Verbal=1",as.numeric(v[known]==1),field=vfield,denominator="Observed GCS with observed verbal score")
       gcs[[length(gcs)+1L]]<-row_desc(db,"Verbal",h,"Verbal=1 documented (including unknown verbal in denominator)",as.numeric(!is.na(v[obs])&v[obs]==1),field=vfield,denominator="All observed GCS; unknown verbal not evidence of V=1")
       if(db=="MIMIC") {
         gcs[[length(gcs)+1L]]<-add_desc("Intubation label",h,"ETT label matching used V",paste0("d__gcs_ett_label_matching_used_v_",ht),sel=obs,den="Observed GCS")
         gcs[[length(gcs)+1L]]<-add_desc("Arithmetic",h,"Reconstruction match",paste0("d__gcs_reconstruction_match_",ht),sel=obs,den="Observed GCS")
       } else {
         nc<-nget(d,paste0("d__numeric_component_n_",ht));both<-obs&!is.na(nc)&nc==3
         gcs[[length(gcs)+1L]]<-row_desc(db,"Arithmetic",h,"Complete numeric components",as.numeric(nc[obs]==3),field=paste0("d__numeric_component_n_",ht),denominator="Observed GCS")
         gcs[[length(gcs)+1L]]<-add_desc("Arithmetic",h,"Recorded vs component sum disagreement",paste0("d__recorded_vs_sum_disagreement_",ht),sel=both,den="Observed GCS with complete components")
         for(vv in c("airway_text_offsets_n_","medication_text_offsets_n_","unable_text_offsets_n_")) gcs[[length(gcs)+1L]]<-row_desc(db,"Special chart text",h,vv,as.numeric(nget(d,paste0("d__",vv,ht))>0),field=paste0("d__",vv,ht))
         gcs[[length(gcs)+1L]]<-add_desc("Timing",h,"Selected GCS with known entry after cutoff",paste0("d__selected_known_entry_after_cutoff_",ht),sel=obs,den="Observed GCS")
         gcs_patterns[[length(gcs_patterns)+1L]]<-cat_desc(db,"GCS entry-restricted comparison",h,get(d,paste0("d__entryrestricted_comparison_",ht)),yy)
       }
       sed<-if(db=="MIMIC")paste0("e__sedative_infusion_gcs_prev2h_",ht) else paste0("e__gcs_sed_positive_prior2h_",ht)
       for(i in c(0,1)) {
         sel<-obs&!is.na(im)&im==i
         gcs[[length(gcs)+1L]]<-row_desc(db,"GCS by concurrent IMV",h,paste0("GCS, IMV at assessment=",i),g[sel],"continuous",NULL,denominator=paste0("Observed GCS; IMV=",i))
         sedation[[length(sedation)+1L]]<-add_desc("GCS-time drug evidence",h,paste0("Recent sedative evidence, IMV=",i),sed,sel=sel,den=paste0("Observed GCS; IMV=",i))
       }
       gcs[[length(gcs)+1L]]<-row_desc(db,"Verbal",h,"Concurrent IMV among V=1",im[known&v==1],denominator="Observed GCS, numeric verbal=1")
       for(drug in c("propofol","dexmedetomidine","midazolam","fentanyl","sedative","sedative_or_fentanyl")) {
         f<-if(db=="MIMIC")paste0("e__",drug,"_infusion_any_0_",ht) else paste0("e__",drug,"_positive_rate_any_",ht)
         sedation[[length(sedation)+1L]]<-add_desc("Cumulative drug evidence",h,drug,f)
       }
       for(f in if(db=="MIMIC")c(paste0("e__sedative_infusion_at_gcs_",ht),sed,paste0("e__sedative_or_fentanyl_infusion_at_gcs_",ht),paste0("e__sedative_or_fentanyl_infusion_gcs_prev2h_",ht)) else paste0("e__",c("gcs_sed_positive_exact_","gcs_sed_positive_prior2h_","gcs_sed_or_fent_positive_exact_","gcs_sed_or_fent_positive_prior2h_"),ht))
         sedation[[length(sedation)+1L]]<-add_desc("GCS-time drug evidence",h,f,f,sel=obs,den="Observed GCS")
       for(i in c(0,1)) {v<-bget(d,sed);sel<-obs&!is.na(v)&v==i;sedation[[length(sedation)+1L]]<-row_desc(db,"GCS by recent sedation",h,paste0("GCS, recent sedative evidence=",i),g[sel],"continuous",NULL,denominator=paste0("Observed GCS; sedative evidence=",i))}
       for(f in c("available","last","max","valid_n")) lactate[[length(lactate)+1L]]<-add_desc("Lactate, mmol/L; -6 h to cutoff",h,f,paste0("e__lactate_",f,"_m6_",ht),if(f=="available")"binary" else "continuous",2)
       # IMV source and timing: do not convert unknown recent-state proxies to zero.
       iv<-bget(d,paste0("imv_status_",ht));sel<-iv==1
       if(db=="MIMIC") {
         for(f in c("upstream_imv_time_n_","raw_imv_evidence_time_n_","raw_imv_evidence_stored_by_cutoff_n_")) imvaudit[[length(imvaudit)+1L]]<-row_desc(db,"IMV positive source support",h,f,as.numeric(nget(d,paste0("e__",f,ht))[sel]>0),field=paste0("e__",f,ht),denominator="Original IMV positives")
         imvaudit[[length(imvaudit)+1L]]<-add_desc("IMV positive source support",h,"Covering interval <=1 point",paste0("e__interval_zero_or_one_point_qc_",ht),sel=sel,den="Original IMV positives")
         for(f in c("recent_state_imv_proxy_2h_","recent_state_imv_proxy_6h_")) imvaudit[[length(imvaudit)+1L]]<-add_desc("Recent-state proxy",h,f,paste0("e__",f,ht))
       } else {
         src<-get(d,paste0("e__imv_source_",ht));gcs_patterns[[length(gcs_patterns)+1L]]<-cat_desc(db,"IMV cutoff source",h,src,yy)
         for(f in c("imv_entryrestricted_status_proxy_","imv_interval_fallback_only_late_documentation_","imv_fallback_unconfirmed_flag_","imv_precutoff_documented_corrob_any_","imv_retrospective_corrob_any_")) imvaudit[[length(imvaudit)+1L]]<-add_desc("IMV source/timing audit",h,f,paste0("e__",f,ht))
         proxy<-bget(d,paste0("e__imv_entryrestricted_status_proxy_",ht));imvaudit[[length(imvaudit)+1L]]<-row_desc(db,"Entry-restricted IMV",h,"Original positive -> proxy negative",as.numeric(proxy[sel]==0),denominator="Original IMV positives")
       }
     }
     for(f in c("new_paired_bg_available_12_24h","m24_bg_carried_forward_from_12h"))bgdetail[[length(bgdetail)+1L]]<-add_desc("Blood gas process",24,f,f)
     for(f in c("ph_change_12_to_24h","pco2_change_12_to_24h"))bgdetail[[length(bgdetail)+1L]]<-add_desc("Blood gas change",24,f,f,"continuous",2)
     g12<-nget(d,"gcs_last_12h");g24<-nget(d,"gcs_last_24h");delta<-g24-g12;both<-!is.na(delta)
     gcs[[length(gcs)+1L]]<-add_desc("GCS change",24,"Same observation at 12h and 24h",if(db=="MIMIC")"d__gcs_24h_same_observation_as_12h" else "d__gcs_same_observation_12_24h",sel=both,den="Both GCS observed")
     for(a in c("increase","unchanged","decrease")) {
       z<-switch(a,increase=delta[both]>0,unchanged=delta[both]==0,decrease=delta[both]<0)
       gcs[[length(gcs)+1L]]<-row_desc(db,"GCS change",24,a,as.numeric(z),denominator="Both GCS observed")
     }
     s12<-bget(d,if(db=="MIMIC")"e__sedative_infusion_gcs_prev2h_12h" else "e__gcs_sed_positive_prior2h_12h")
     s24<-bget(d,if(db=="MIMIC")"e__sedative_infusion_gcs_prev2h_24h" else "e__gcs_sed_positive_prior2h_24h")
     for(a in 0:1)for(b in 0:1) {
       ii<-which(both&s12==a&s24==b)
       sedation[[length(sedation)+1L]]<-row_desc(db,"Paired recent sedative documentation",24,paste0("Delta GCS; sedative evidence ",a," -> ",b),delta[ii],"continuous",NULL,denominator="Both GCS and recent drug flags observed")
       sedation[[length(sedation)+1L]]<-row_desc(db,"Paired recent sedative documentation",24,paste0("GCS increased; sedative evidence ",a," -> ",b),as.numeric(delta[ii]>0),denominator="Both GCS and recent drug flags observed")
     }
     v12<-nget(d,if(db=="MIMIC")"d__gcs_verbal_used_12h" else "d__gcs_verbal_at_offset_12h");v24<-nget(d,if(db=="MIMIC")"d__gcs_verbal_used_24h" else "d__gcs_verbal_at_offset_24h")
     iv12<-bget(d,"imv_status_12h");iv24<-bget(d,"imv_status_24h")
     for(a in 0:1)for(b in 0:1) {
       idx<-which(iv12==a&iv24==b);txcross[[length(txcross)+1L]]<-data.frame(cohort=db,transition=paste0(a," -> ",b),n=length(idx),pct=pct(length(idx),N),deaths=sum(yy[idx]),death_pct=pct(sum(yy[idx]),length(idx)))
       s<-idx[both[idx]];gcs[[length(gcs)+1L]]<-row_desc(db,"GCS change by cutoff IMV",24,paste0("Delta GCS, ",a," -> ",b),delta[s],"continuous",NULL,denominator="Both GCS observed")
       s<-which(both&!is.na(v12)&!is.na(v24)&(v12==1)==as.logical(a)&(v24==1)==as.logical(b));gcs[[length(gcs)+1L]]<-row_desc(db,"GCS change by verbal transition",24,paste0("Delta GCS, V=1 flag ",a," -> ",b),delta[s],"continuous",NULL,denominator="Both GCS and both verbal scores observed")
       gcs[[length(gcs)+1L]]<-row_desc(db,"GCS change by verbal transition",24,paste0("GCS increased, V=1 flag ",a," -> ",b),as.numeric(delta[s]>0),denominator="Both GCS and both verbal scores observed")
     }
     # Diagnostic composition and strata. Keep eICU missing primary coding distinct.
     anydx<-bget(d,"c__explicit_aecopd_or_arf_any_flag");primary<-bget(d,if(db=="MIMIC")"c__explicit_aecopd_or_arf_seq1_flag" else "c__explicit_aecopd_or_arf_primary_any_flag")
     avail<-if(db=="MIMIC")bget(d,"c__seq1_unique_valid_flag")==1 else nget(d,"c__diagnosis_primary_n_nonblank_icd_rows")>0
     for(f in c("aecopd_explicit_any_flag","arf_any_flag","acute_on_chronic_rf_any_flag","explicit_aecopd_or_arf_any_flag",if(db=="MIMIC")c("aecopd_explicit_seq1_flag","arf_seq1_flag","explicit_aecopd_or_arf_seq1_flag") else c("aecopd_explicit_primary_any_flag","arf_primary_any_flag","explicit_aecopd_or_arf_primary_any_flag","explicit_aecopd_or_arf_by24_flag","copd_eligibility_by24_flag"))) diagnosis[[length(diagnosis)+1L]]<-add_desc("Diagnosis codes",NA,f,paste0("c__",f))
     diagnosis[[length(diagnosis)+1L]]<-row_desc(db,"Primary ICD coverage",NA,"Available primary ICD",as.numeric(avail))
     eq(db,"any-position subgroup N",cnt(anydx),if(db=="MIMIC")580 else 1628);eq(db,"primary subgroup N",cnt(primary),if(db=="MIMIC")117 else 920)
     eq(db,"any-position subgroup deaths",sum(yy[which(anydx==1)]),if(db=="MIMIC")146 else 206);eq(db,"primary subgroup deaths",sum(yy[which(primary==1)]),if(db=="MIMIC")24 else 89)
     for(f in if(db=="MIMIC")c("c__seq1_icd_title","c__first_careunit","c__admission_type","c__admission_location") else c("c__apache_admission_dx","c__unittype","c__unitadmitsource","c__hospitaladmitsource"))dxcat[[length(dxcat)+1L]]<-cat_desc(db,f,NA,get(d,f),yy)
     strata<-list(all=rep(TRUE,N),any_AECOPD_ARF=anydx==1,not_any_AECOPD_ARF=anydx==0,primary_AECOPD_ARF=primary==1,other_known_primary=avail&primary==0,no_usable_primary_ICD=!avail,not_primary_or_unknown=is.na(primary)|primary==0)
     for(nm in names(strata)) {
       sel<-which(strata[[nm]]);k<-length(sel);dxgroups[[length(dxgroups)+1L]]<-data.frame(cohort=db,subgroup=nm,n=k,cohort_N=N,deaths=sum(yy[sel]),death_pct=pct(sum(yy[sel]),k),NIV_documented_n=cnt(bget(d,"e__niv_documented_evidence_any_0_6h")[sel]),NIV_documented_pct=pct(cnt(bget(d,"e__niv_documented_evidence_any_0_6h")[sel]),k),vaso_documented_n=cnt(bget(d,"e__vaso_documented_evidence_any_0_6h")[sel]),vaso_documented_pct=pct(cnt(bget(d,"e__vaso_documented_evidence_any_0_6h")[sel]),k),IMV_24h_n=cnt(iv24[sel]),IMV_24h_pct=pct(cnt(iv24[sel]),k))
     }
     # Treatment evidence by source, not a comparison of confirmed treatment rates.
     for(h in c(6,12,24)) {
       ht<-paste0(h,"h")
       common<-paste0("e__",c("niv_documented_evidence_any_0_","vaso_documented_evidence_any_0_"),ht)
       old<-if(db=="MIMIC")paste0("e__",c("niv_any_0_","vasopressor_any_0_","raw_niv_core_any_0_","upstream_niv_core_any_0_","raw_vaso_positive_rate_any_0_","raw_vaso_infusion_any_0_"),ht) else paste0("e__",c("niv_legacy_any_0_","vaso_legacy_any_0_","niv_specific_chart_unconflicted_any_0_","niv_treatment_validated_any_0_","vaso_systemic_order_any_0_","vaso_infusion_positive_any_0_","vaso_infusion_positive_drugrate_any_0_"),ht)
       for(f in c(common,old))therapy[[length(therapy)+1L]]<-add_desc("Treatment documentation by source",h,f,f)
       for(k in seq_len(2)) {
         x<-bget(d,old[k]);y<-bget(d,common[k]);eq(db,paste("Complete old/new treatment flags",h,k),sum(is.na(x)|is.na(y)),0)
         for(a in 0:1)for(b in 0:1) {
           nn<-sum(x==a&y==b);treatment_cross[[length(treatment_cross)+1L]]<-data.frame(cohort=db,cutoff_h=h,treatment=c("NIV","Vasopressor")[k],legacy=a,revised=b,n=nn,cohort_N=N,pct=pct(nn,N))
         }
       }
       f<-if(db=="MIMIC")paste0("e__imv_any_0_",ht) else paste0("e__imv_any_source_evidence_",ht)
       therapy[[length(therapy)+1L]]<-add_desc("IMV cumulative evidence",h,f,f)
       if(h!=6) {
         f<-if(db=="MIMIC")paste0("e__niv_to_imv_documented_0_",ht) else paste0("e__legacy_niv_then_imv_chart_sequence_",ht)
         therapy[[length(therapy)+1L]]<-add_desc("NIV followed by IMV documentation (not NIV failure)",h,f,f)
       }
       if(db=="MIMIC")for(f in paste0("e__",c("raw_device_time_n_0_","reason_01_exact_device_retained_n_0_","reason_04_no_eligible_flow_and_no_od_n_0_"),ht)) if(h!=12) {
         v<-nget(d,f);therapy[[length(therapy)+1L]]<-row_desc(db,"NIV timepoint QC",h,paste0(f,"; sum of distinct patient-times=" ,sum(v,na.rm=TRUE)),v,"continuous",0,f)
       }
     }
     # Outcome ascertainment: observed discharge/death endpoints; no post-discharge survival imputation.
     if(db=="MIMIC") {
       hos<-as.numeric(difftime(parse_time(d$dischtime),parse_time(d$landmark_time),units="days"));icu<-as.numeric(difftime(parse_time(d$icu_outtime),parse_time(d$landmark_time),units="days"));alive<-ifelse(is.na(d$hospital_expire_flag),NA,d$hospital_expire_flag==0);missingstat<-is.na(d$hospital_expire_flag)
     } else {
       hos<-(nget(d,"hospitaldischargeoffset")-nget(d,"landmark_offset_min"))/1440;icu<-(nget(d,"unitdischargeoffset")-nget(d,"landmark_offset_min"))/1440;stat<-tolower(trimws(as.character(d$hospitaldischargestatus)));alive<-ifelse(stat%in%c("alive","expired"),stat=="alive",NA);missingstat<-is.na(alive)
     }
     outcome[[length(outcome)+1L]]<-row_desc(db,"Outcome",24,"Primary 28-day post-landmark hospital death",yy)
     outcome[[length(outcome)+1L]]<-add_desc("Outcome",24,"Any hospital death (original)","hospital_mortality")
     outcome[[length(outcome)+1L]]<-row_desc(db,"Outcome",24,"Hospital discharge status unknown",as.numeric(missingstat))
     eq(db,"missing hospital status",sum(missingstat),if(db=="MIMIC")0 else 22)
     outcome[[length(outcome)+1L]]<-row_desc(db,"Time after landmark",24,"Hospital exit, days",hos,"continuous")
     outcome[[length(outcome)+1L]]<-row_desc(db,"Time after landmark",24,"ICU exit, days",icu,"continuous")
     for(day in c(7,28)) {
       # 1 = confirmed alive discharge in window; unknown status/offset remains NA where relevant.
       z<-ifelse(!is.na(hos)&hos>day,0,ifelse(!is.na(hos)&hos>=0&hos<=day&!is.na(alive),as.numeric(alive),NA_real_))
       outcome[[length(outcome)+1L]]<-row_desc(db,"Discharge ascertainment",24,paste0("Known alive hospital discharge by day ",day),as.numeric(!is.na(z)&z==1),denominator="All landmark patients; unknowns not confirmed alive")
       outcome[[length(outcome)+1L]]<-row_desc(db,"Discharge ascertainment",24,paste0("Unknown alive-discharge classification by day ",day),as.numeric(is.na(z)))
       outcome[[length(outcome)+1L]]<-row_desc(db,"Discharge ascertainment",24,paste0("ICU exit by day ",day),ifelse(is.na(icu),NA,as.numeric(icu>=0&icu<=day)),denominator="All landmark patients; ICU exit includes death/transfer")
     }
     outcome[[length(outcome)+1L]]<-add_desc("Outcome",24,"Original discharged alive within 7d flag","discharged_alive_within_7d")
     outcome[[length(outcome)+1L]]<-row_desc(db,"Outcome",24,"Primary non-event among unknown hospital status",as.numeric(yy[missingstat]==0),denominator="Unknown hospital discharge status only")
   }
   sheets$PREDICTORS_12_24<-bind(pred);sheets$PAIRED_CHANGES<-bind(change);sheets$BG_PROCESS<-bind(bgdetail)
   sheets$DIAGNOSIS_FLAGS<-bind(diagnosis);sheets$ADMISSION_DIAGNOSES<-bind(dxcat);sheets$DIAGNOSIS_SUBGROUPS<-bind(dxgroups)
   sheets$GCS_AUDIT<-bind(gcs);sheets$GCS_SOURCE_PATTERNS<-bind(gcs_patterns);sheets$SEDATION_AUDIT<-bind(sedation)
   sheets$TREATMENT_SOURCE<-bind(therapy);sheets$TREATMENT_OLD_NEW<-bind(treatment_cross);sheets$IMV_TRANSITIONS<-bind(txcross);sheets$IMV_TIMING<-bind(imvaudit);sheets$LACTATE<-bind(lactate);sheets$OUTCOME_DISCHARGE<-bind(outcome)
   # Explicit missingness for all ten domains, un-imputed; observed vs missing at 24h GCS.
   sheets$MODEL_MISSING<-sheets$PREDICTORS_12_24[,c("cohort","cutoff_h","characteristic","field","n_total","n_observed","n_missing","missing_pct")]
   eobs<-!is.na(E$gcs_last_24h);z<-list();for(v in c("age","female","eligibility_ph","eligibility_pco2",model24[5:7],model24[9:10],yvar,"e__niv_documented_evidence_any_0_6h","e__vaso_documented_evidence_any_0_6h"))z[[length(z)+1L]]<-comp(v,get(E,v)[eobs],get(E,v)[!eobs],if(v%in%c("female",model24[10],yvar,"e__niv_documented_evidence_any_0_6h","e__vaso_documented_evidence_any_0_6h"))"binary" else "continuous",if(grepl("_ph$",v))2 else 1,v)
   sheets$EICU_GCS_OBS_MISSING<-bind(z)
   # Full original source summaries for traceability. One row per field, not patient-level.
   sheets$S2_SOURCE_COUNTS<-bind(lapply(names(up),function(db){t<-up[[db]]$therapy_summary;data.frame(cohort=db,field=names(t),value=vapply(t,function(x)as.character(x[1]),character(1)))}))
   sheets$NOTES<-data.frame(note=c(
     "R1 is descriptive: no imputation, fitting, calibration, confidence intervals or inferential subgroup performance.",
     "TABLE1_REVISED and TABLE1_TREATMENT_AUDIT: group A=MIMIC (1009), B=eICU (2112). Revised treatment rows are documentation evidence; legacy rows for audit only.",
     "S2_MIMIC and S2_EICU: group A=with early BG, B=without early BG. MIMIC historical grouping is early ART and is checked against complete paired ART records in R0; eICU grouping is valid paired BG. S2 aggregate treatment flags cannot be reconstructed at patient level.",
     "Binary percentages use nonmissing observations except explicitly labeled full-cohort documentation counts. Continuous: median (Q1-Q3), quantile type 7. SMD uses mean/pooled SD or pooled Bernoulli SD; race generalized categorical SMD.",
     "R1 primary Table 1 retains the original 24h layout; full 12h/24h values and observed paired changes are in PREDICTORS_12_24/PAIRED_CHANGES. A change of zero may represent carried-forward observations.",
     "eICU NIV treatment offset is documentation time, not verified start; vasopressor orders are not proof of administration. MIMIC and eICU source definitions differ. No causal comparison of treatment rates.",
     "ICD diagnoses are retrospective; MIMIC seq_num=1 and eICU Primary priority are distinct constructs. eICU APACHE diagnosis labels are retained verbatim. Do not use text-candidate regex flags.",
     "Figure 1: mutually exclusive order death -> hospital exit -> ICU exit; original eICU 44+38+312 inconsistent with 2504-2112. New audit: 46+36+310=392. Raw nondeath counts overlap (46+37+347-1-2-35=392). This does not reconstruct exact historical 44/38/312 algorithm.",
     "GCS V=1 is not proof of intubation. Medication/IMV associations are descriptive; eICU point infusion documentation is not MIMIC infusion interval. Negative evidence does not prove no exposure.",
     "IMV retrospective intervals retained; entry-restricted eICU proxy and MIMIC recent-state proxy are not gold standards. Unknown proxy values remain missing. No real-time deployment claim.",
     "Discharge outcome: 28-day post-landmark in-hospital death only; discharged alive not a known 28-day survivor. Report 22 eICU unknown discharge statuses separately; R7 evaluates fixed predictions after excluding unknown hospital discharge statuses.",
     "SAPS II/SOFA/OASIS comparisons and all model performance analyses are reserved for R2-R7. No changes to R0 data.",
     "GCS score summaries preserve fractional sample medians and quartiles (up to two decimal places); no score values or quantile computations were changed.",
     paste("Script version",version),paste("Public release",release_revision),paste("Completed",format(Sys.time()))))
   sheets$SESSION<-data.frame(line=capture.output(sessionInfo()))
   eq("R1","IMV transition totals",as.numeric(tapply(sheets$IMV_TRANSITIONS$n,sheets$IMV_TRANSITIONS$cohort,sum)[c("MIMIC","EICU")]),c(1009,2112))
   eq("R1","model missingness rows",nrow(sheets$MODEL_MISSING),40)
   check("R0","input snapshot unchanged during analysis",identical(tools::md5sum(snapshot_files),snapshot_hashes),
         "R0 marker and four RDS MD5 hashes", "Unchanged")
   save_report()
   if(!identical(tools::md5sum(snapshot_files),snapshot_hashes))
     stop("R0 input files changed while writing the R1 report. Rerun R1 after R0 has completed.",call.=FALSE)
   workbook_hash<-unname(tools::md5sum(target))
   if(anyNA(workbook_hash)) stop("Cannot hash R1_RESULTS.xlsx",call.=FALSE)
   # PASS is written only after report and input checks are complete.
   writeLines(c("R1 PASS",paste("Version:",version),paste("Public release:",release_revision),
      paste("Completed:",format(Sys.time())),paste("QC checks:",length(qc)),paste("Workbook:",target),
      paste("Workbook MD5:",workbook_hash),paste("R0 input MD5:",basename(snapshot_files),unname(snapshot_hashes))),pass,useBytes=TRUE)
   cat("\nR1 PASS: ",target,"\n",sep="")
   invisible(sheets)
 },error=function(e) {
   if(file.exists(pass)) unlink(pass)
   writeLines(c("R1 FAILED",conditionMessage(e),"Do not use any old R1_RESULTS.xlsx without a fresh R1_PASS.txt."),fail,useBytes=TRUE)
   stop("R1 FAILED: ",conditionMessage(e),"\nSee R1_FAILED.txt",call.=FALSE)
 })
}
R1_results <- main()
