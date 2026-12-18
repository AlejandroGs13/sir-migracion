# Feature: sir-migracion

Objective: migrate SIR (Oracle, schema SIRDBA1) into IFREO (PostgreSQL) outside Flyway and outside app startup, fixing findings H1–H16 of the analysis.
Repos: `sir-migracion` (branch `main`) and `ifreo-back` (branch `feature/sir-migracion-fuera-de-flyway`, worktree `ifreo-back-worktrees/sir-fuera-de-flyway`).
Delivery: ask-on-risk. Runner: psql scripts (`run.sh`); ifreo-back: `./mvnw test` with JDK 21.

## Specs

- **S1** SIR is migrated separately and leaves Flyway: "si hace falta migrar sir aparte y vamos a sacarlo de flyway, y resolvamos todo lo demas".
- **S2** It never runs on app startup: "ahorita nos e debe ejecutar en cada corrida de la app". Execution is manual: "o puede ser un script directo en sql de postgrest que se ejecute manual mente". *Assumption:* option 2 of the analysis (phased SQL scripts + procedures outside Flyway, `run.sh`), chosen under "hagamos esto de la mejor manera con todo lo ya analizado".
- **S3** Source is the Oracle Data Pump export: "ya tengo un .dmp de la base de datos de oracle pesa 3gb". Observed: expdp, Oracle 11.2.0, Windows, charset WE8MSWIN1252, schema SIRDBA1; contains IMXOPERACION, IMXLIBROS01, IMXHIPOTECAS, IMXARRENDAMIENTO, IMXAC, IMXRESOLUCIONES, IMXPLANESTATAL, IMX_DOCUMENTO, IMX_PAGINA, IMX_VOLUMEN, plus IMXCERTIFICADOS, IMXCOMERCIO, IMXINDICE (not handled today).
- **S4** Fix every finding of the analysis ("resolvamos todo lo demas"): H1–H16 in `analisis-migracion-sir.html`, including antecedent linking (H13) and office (H14).
- **S5** *Assumption:* the shared database `difreodb` stays read-only for this work ("no modifiques nada solo analizamos peudes hacer select"); all writes go to a local database until the user approves otherwise.

## Tasks

| ID | Specs | Route | Status | Evidence |
|----|-------|-------|--------|----------|
| T1 | S1, S2 | inline | done, commit `fd8956e2` (ifreo-back) | ifreo-back: V282 drops sirdba1_migracion routines and matviews; SIR removed from `FlywayDataInitializer` and `application.properties.example`. V282 tested on scratch DB (no schema, first run, idempotent rerun, table kept, foreign dependency blocks drop). Compile OK with JDK 21. |
| T2 | S3 | inline | done | Dump identified as expdp 11.2 SIRDBA1. |
| T3 | S3 | inline | done | Export the SIR tables from local Oracle to local Postgres schema `sirdba1` (CSV + `\copy`). |
| T4 | S4 | inline | done | Data-quality profiling (Fase 0) on local data. |
| T5 | S2, S4 | inline | pending | `sql/00_esquemas.sql`: schemas `sir_staging`, `sir_migracion`, control tables (`lote`, `migracion`, `incidencias`). |
| T6 | S4 | inline | pending | Typed staging + bulk validation + act equivalences. |
| T7 | S4 | inline | pending | Set-based, idempotent load per section (I–VI, operations I–VII, IX), documents. |
| T8 | S4 | inline | pending | Antecedent linking, incidences only on failure, reconciliation, rollback. |
| T9 | S4 | inline | pending | Acceptance: reconciliation, rerun, rollback, traslative history sample. |

## Log

- **L1** (2026-12-07, verbatim): "me pidieron analizar las migraciones de sir, fiate en la migraciones de db.migracion estan como sir funtions, fijate lo que hace con esa informacion migramos informacion de una base de datos oracle informacion de SIR, analiza el proyecto y que se puede hacer, tambien pueden entrar a ver la db para ver que tiene no modifiques nada solo analizamos peudes hacer select"
- **L2** (2026-12-07, verbatim): "si hace falta migrar sir aparte y vamos a sacarlo de flyway, y resolvamos todo lo demas"
- **L3** (2026-12-09, verbatim): "ahorita nos e debe ejecutar en cada corrida de la app, tal vez podamos tener la migracion algun metodo o endpoint que solo puedan correr los administradores"
- **L4** (2026-12-09, verbatim): "o puede ser un script directo en sql de postgrest que  se ejecute manual mente, dame opciones de como hacer esto"
- **L5** (2026-12-17, verbatim): "podemos iniciar con alguna este cambio, ya tengo un .dmp de la base de datos de oracle pesa 3gb, hagamos esto de la mejor manera con todo lo ya analizado"
- **L6** (2026-12-17): Dump at `~/Desktop/10122026_223255.26.DMP` (3.4 GB) is Data Pump; it needs an Oracle instance (impdp) to read. Plan: local Oracle Free in Docker → CSV → local Postgres `sirdba1`. Docker Desktop installed but not running; local Postgres 15 running on 5432.
- **L7** (2026-12-17): T1 done in worktree (ifreo-back has unrelated uncommitted user changes on `develop`, left untouched). New decision P10: what to do with IMXCERTIFICADOS, IMXCOMERCIO, IMXINDICE. Flyway number V282 may collide with teammates' new migrations; recheck before merging.
- **L8** (2026-12-17): T1 committed as `fd8956e2` (Risk: item 1, migration drops DB routines in every environment). Offline `test-compile` OK; full `./mvnw test` could not run offline (surefire-junit-platform 3.1.2 not cached). Review assess: high (escalated item 1), consent pending. Team commit style uses a Jira prefix (`IFREO-XXXX`); ticket number pending.
- **L9** (2026-12-17): User granted review of `fd8956e2` and authorized Docker + Oracle image + Maven plugin download. Native gentle-ai review could not run: its reviewer transport failed with "OAuth session expired and could not be refreshed" (local `claude` CLI login); lineage `review-6333c3d13064adef` left open. Independent verifier: PASS on all 5 items (V282 scope, no runtime references, no V282 collision, ERPP path byte-identical, PG 11+ compatible); advisory: confirm on servers there are no `vm_imx*` outside `sirdba1_migracion` before deploying. Full suite: 806 tests, 1 failure `NotaryActivationPostgresIntegrationTest.postgresSerializesActivationAndFiltersBothBandejaTabsBySifreoOrigin`, which also fails twice on `origin/develop` (pre-existing, not caused by this change).
- **L10** (2026-12-17): Oracle Free image `gvenzl/oracle-free:23-slim-faststart` (6.1 GB) pulled; container `sir-oracle` started with the dump mounted read-only. Pipeline script `oracle/oracle.sh` (start/import/export/load/stop) and `oracle/tables.txt`; secrets in git-ignored `local.env`.
- **L11** (2026-12-17): First impdp rejected 3 rows (ORA-12899): dump is WE8MSWIN1252, Oracle Free is AL32UTF8, accented text grows in bytes. Fix: import metadata, switch VARCHAR2 to CHAR semantics, then import data; indexes, grants and ref constraints excluded (a functional index blocked the column change; grants/FKs point to objects not imported). Result: all rows imported, 0 errors.
- **L12** (2026-12-17): Export to CSV + load into local database `sir_local`, schema `sir_raw` (all columns `text`): counts equal Oracle for all 13 tables — IMXOPERACION 408,863; IMXLIBROS01 454,848; IMXHIPOTECAS 113,295; IMXARRENDAMIENTO 336; IMXAC 14,094; IMXRESOLUCIONES 8,310; IMXPLANESTATAL 28; IMXCERTIFICADOS 40; IMXCOMERCIO 83,419; IMXINDICE 81; IMX_DOCUMENTO 3,714,160; IMX_PAGINA 20,134,313; IMX_VOLUMEN 14,024. Export 1m36s, load 53s, CSV 2.4 GB in git-ignored `out/`.
- **L13** (2026-12-17): Decision: `IMX_PAGINA.ANOTACIONES` (LONG RAW, 299 of 20M rows non-null) is not exported; the migration only reads page file paths. Finding for Fase 0: 4,066 IMXOPERACION.ADQUIRIENTES values contain `Ã`/`Â` already in Oracle (likely double-encoded at capture), preserved as-is.
- **L14** (2026-12-17): Fase 0 profile (`sql/fase0_perfilado.sql`, output `out/fase0_perfil.txt`, ~1 min). Findings:
  - F1 Dates with 2-digit year (rejected by the old rule): IMXLIBROS01 finscripcion 142,528, fprelacion 62,415, finstrumento 23,419. Also year < 1900 (4,451 in IMXHIPOTECAS), non-existent dates (00/00/1995), future dates (2066, 2983), free text ("01 DE FEBRERO 1937").
  - F2 Antecedents: of the well-formed ones that match, 381,186 point to exactly 1 record, 203,920 to several records (ambiguous `tomo;registro`), 57,383 to placeholder tomo/registro `0`. Malformed: 59,049. Not found: 27,052. H13 linking needs a rule for ambiguous keys.
  - F3 `tomo;registro` is not unique per section (section 1: 125,468 repeated keys); IMXOPERACION has 241,406 rows with empty tomo or registro.
  - F4 `activo` is `N` in practically every row; the old migration ignores it (always TRUE).
  - F5 Notario: `0` (foreign notary) 25,219; non-numeric 55. Monto: 124 invalid (e.g. `-2`). Exempt folios EX/EZ: 15,327.
  - F6 Double-encoded text (Ã/Â): 43,000+ rows, mostly IMXOPERACION and IMXLIBROS01.
  - F7 Documents: 3.7M; ~13k reference a non-existent record (many `id_gabinete = -1`); ~33k documents without pages; every page volume exists. USR_GRALES (31 docs) has no register table.
  - F8 IMXOPERACION has 65 rows with `tipo_caso` outside 1-9/1001-1009 (e.g. "COMPRA VENTA PRIVADA").
- **L15** (2026-12-17, verbatim): "vaaa no subas nada a github todo en local". Business docs from Confluence page "BASE DE DATOS SIR(oracle)" (Drive) summarized in `docs/contexto-negocio.md`. Answers: F1 resolved by MigracionSIR.docx — 2-digit years, dates < 01/01/1900 and invalid dates go to incidencia; empty, blank or year 0 → NULL (future dates: not covered). Notario 0/00/000/0000 = foreign → incidencia; tipo_notario 1 local, 2 foreign. tipo_caso 1001-1009 (ventanilla única) map to 1-9 with a flag; 7 = anotaciones marginales, 8 = certificados (no mapping sheet). VOLUMEN and PAGO always go to incidencia. Vigencia (section I): active when its tomo/registro is not referenced as an antecedent; other sections false. P10: IMXCERTIFICADOS/IMXCOMERCIO/IMXINDICE are not in the migration list. Not covered by docs: ambiguous antecedents (F2), ACTIVO='N', EX/EZ folios, encoding repair, oficina, ERPP overlap, documents with id_gabinete -1. Drive dump 29112024 is older than ours (10122026).
- **L16** (2026-12-18, verbatim): "puedes revisar si se repite tambien la seccion?". Result: excluding empty and zero keys, 167,412 `seccion;tomo;registro` keys repeat; 167,212 of them are the same key in the section table AND in IMXOPERACION (different id_gabinete), only 198 repeat inside one section table. Section I: 125,399 LIBROS01×OPERACION pairs, 125,197 with the same inscription date (to the second), 124,742 same act, 125,098 same notary → the same inscription stored twice. 125,328 of the 134,272 OPERACION section-I rows have a LIBROS01 twin. Finding H17: the old migration loads both (`mig_seccion_N` from the section table and `mig_seccion_N_operacion` from IMXOPERACION, V241:66 and :695) with no deduplication → ~167k duplicate records in IFREO. F2 is therefore mostly not ambiguity: once pairs are merged, 208,953 of the "ambiguous" antecedents resolve to one record; only 52 stay ambiguous (true duplicates inside one table).
- **Next:** decision on how to merge LIBROS01/section tables with their IMXOPERACION twin, then T5.
