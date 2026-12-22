# Edmonton City Operations Analytics

An automated Azure data pipeline and analytics layer for the City of Edmonton's live
311 service-request data (~900K requests a year). It answers the questions a city
operations manager actually asks:

1. **Which wards have the slowest resolution times?**
2. **How does demand change with the seasons?**
3. **Where should crews go next month?**

> Status: **Phase 1 live on Azure** (daily ingest since Dec 2026). Power BI, forecasting and the
> SLA-breach model are next, see [Roadmap](#roadmap).

## Results (Phase 1)

- **3.6 million requests** loaded (January 2023 to today), refreshed automatically every night at 3 AM Edmonton time
- **0 rejected rows**; text inconsistencies in the source (e.g. doubled spaces in service names) cleaned on load
- **2,627 service types** with derived SLA targets, from 1 day to 333 days, which is why a single city-wide target would be meaningless
- **57% of 311 contacts are answered on the phone** ("Full Service") and never reach a crew, so ward analysis uses only the 1.5M requests referred to City crews
- Runs on Azure's free tier: **2.2 GB of the 32 GB** free database, about 10% of the monthly free compute for the full 3.6M-row backfill

### First finding: the "slowest ward" isn't slower

Métis's median crew request takes **2.5× longer to close** than Sspomitapi's (2.0 vs 0.8 days over the last 90 days, as of December 2026),
yet both wards meet their service targets at the same rate (**~86%**). The gap comes mostly from the work mix:
traffic signal and street light repairs are **10.5% of Métis's crew work vs 1.6% in Sspomitapi**, while a third of
Sspomitapi's requests are parking complaints that usually close fast. The one category where Métis is genuinely
slower is also those repairs (13.4 vs 9.4 days average): the first place an operations manager should look.

| | |
|---|---|
|![Azure resources](docs/img/RESOURCE-group.png) | 
|![Daily load log](docs/img/load-log.png) |
|![Ward scorecard](docs/img/ward-scorecard.png) | 
|![Free-tier database](docs/img/database-overview.png) |

## Architecture

```mermaid
flowchart LR
    A["Edmonton Open Data<br/>311 Requests API<br/>(Socrata SODA)"] -->|daily timer| B["Azure Function<br/>(Python)"]
    B -->|raw gzipped JSON| C[("Blob Storage<br/>raw zone")]
    B -->|bulk insert| D["Azure SQL<br/>stg.requests_raw"]
    D -->|"dw.usp_load_requests<br/>clean · dedupe · MERGE"| E[("Star schema<br/>dw.*")]
    E --> F["Power BI report"]
    E --> G["Python models<br/>forecast · SLA risk"]
    G -->|scores| E
```

| Layer | What it does | Built with |
|---|---|---|
| Ingest | Pulls new and changed requests every day; keeps a raw copy of every API page | Azure Functions (timer), Blob Storage, managed identity |
| Warehouse | Types and cleans the data, removes duplicates, upserts a star schema, logs every run | Azure SQL Database (T-SQL procedures) |
| Metrics | SLA targets, breach flags, weekly backlog snapshots, business-question views | T-SQL |
| Report | 3–4 page operations report (Phase 2) | Power BI, DAX |
| Models | Weekly demand forecast vs baseline; SLA-breach classifier with SHAP (Phase 3) | Python, LightGBM, SHAP |

### Star schema

```mermaid
erDiagram
    FACT_REQUEST }o--|| DIM_DATE : created_date_key
    FACT_REQUEST }o--|| DIM_SERVICE : service_key
    FACT_REQUEST }o--|| DIM_WARD : ward_key
    FACT_REQUEST }o--|| DIM_NEIGHBOURHOOD : neighbourhood_key
    FACT_REQUEST }o--|| DIM_STATUS : status_key
    FACT_REQUEST }o--|| DIM_CHANNEL : channel_key
    FACT_BACKLOG_WEEKLY }o--|| DIM_DATE : week_end_date_key
    FACT_BACKLOG_WEEKLY }o--|| DIM_SERVICE : service_key
    FACT_BACKLOG_WEEKLY }o--|| DIM_WARD : ward_key
    DIM_SERVICE ||--o| SLA_TARGET : service_key
```

Column-level detail: [docs/data_dictionary.md](docs/data_dictionary.md).

## Design decisions (and why)

* **Incremental loads that catch status changes.** A 311 request changes after it is created
  (open → closed). Each run re-pulls requests *created* in the last 14 days **or** *closed* in
  the last 7, then `MERGE`s them, so old tickets that finally close are never stuck as "open".
* **Raw zone first.** Every API page is saved to Blob Storage before it touches SQL. If a
  transform has a bug, the warehouse can be rebuilt without calling the API again.
* **Staging is all text; typing happens in SQL with `TRY_CONVERT`.** One malformed value
  can't fail a load; bad rows are counted in `etl.load_log` and flagged in `dq_flags`.
* **No passwords anywhere.** The function authenticates to Blob Storage and Azure SQL with its
  managed identity; local scripts use your `az login`.
* **SLA targets are derived, and labelled as such.** The open data has no official targets, so
  a request "breaches" when it takes longer than 80% of similar past requests (details in
  [05_sla.sql](sql/05_sla.sql)). Results are framed that way, not as official City performance.
* **Weekly backlog snapshots.** "How many requests were open on date X" is expensive to compute
  live, so it is stored as its own fact table and only the recent weeks are recomputed daily.

## Repository layout

```
function_app.py         Azure Function: daily timer + manual HTTP trigger
pipeline/               extract (SODA API) -> storage (raw blobs) -> load (Azure SQL)
sql/                    00-07 create every object (idempotent); 99 = data-quality checks
scripts/profile_api.py  profile the live dataset -> docs/data_profile.md
scripts/backfill.py     one-off historical load, month by month
scripts/apply_sql.py    run sql/00-07 against the database
infra/deploy.sh|.ps1   create the Azure resources (az CLI; bash or PowerShell)
tests/                  unit tests, API mocked
```

## Setup

You need: an Azure subscription (Azure for Students works), [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli),
[Azure Functions Core Tools v4](https://learn.microsoft.com/azure/azure-functions/functions-run-local),
[ODBC Driver 18 for SQL Server](https://learn.microsoft.com/sql/connect/odbc/download-odbc-driver-for-sql-server), Python 3.11.

**0. Guardrails first.** Azure portal → Cost Management → Budgets → create a monthly budget of
$10 with an email alert at 50%. Do this before creating anything.

**1. Local environment**

```bash
python -m venv .venv
source .venv/bin/activate          # Windows PowerShell: .venv\Scripts\Activate.ps1
pip install -r requirements-dev.txt
pytest -q                                              # 16 tests, no Azure needed
python scripts/profile_api.py                          # writes docs/data_profile.md
```

Read `docs/data_profile.md` before going further. Check the `request_status` values: the load
treats `Open` and `In Progress` as open and everything else as closed. If the data uses other
words, edit that rule in `sql/04_load_proc.sql`.

**2. Azure SQL Database (free offer, from the terminal)**

Azure for Students allows only a few regions; this project uses **Sweden Central** (in Dec 2026
Canada Central didn't offer the free database and North Central US refused new SQL servers).
The server accepts only Microsoft Entra sign-ins, so there's no database password.

```powershell
az login
$RG = "rg-yeg311"; $SERVER = "sql-yeg311-<you>-se"; $LOC = "swedencentral"
$myId = az ad signed-in-user show --query id -o tsv
$myName = az ad signed-in-user show --query userPrincipalName -o tsv
az group create -n $RG -l $LOC -o none
az sql server create -g $RG -n $SERVER -l $LOC --enable-ad-only-auth --external-admin-principal-type User --external-admin-name $myName --external-admin-sid $myId
az sql server firewall-rule create -g $RG -s $SERVER -n AllowAzureServices --start-ip-address 0.0.0.0 --end-ip-address 0.0.0.0
$myIp = Invoke-RestMethod https://api.ipify.org
az sql server firewall-rule create -g $RG -s $SERVER -n MyLaptop --start-ip-address $myIp --end-ip-address $myIp
az sql db create -g $RG -s $SERVER -n yeg311 --edition GeneralPurpose --compute-model Serverless --family Gen5 --capacity 2 --use-free-limit --free-limit-exhaustion-behavior AutoPause
```

**3. Everything else**

```bash
az login
SQL_SERVER=<server>.database.windows.net SQL_DATABASE=yeg311 ./infra/deploy.sh   # macOS/Linux/Git Bash
.\infra\deploy.ps1 -SqlServer <server>.database.windows.net                     # Windows PowerShell
```

**4. Build the warehouse and load history**

```bash
export SQL_SERVER=<server>.database.windows.net SQL_DATABASE=yeg311   # PowerShell: $env:SQL_SERVER = "..." etc.
export STORAGE_ACCOUNT_URL=https://<storage>.blob.core.windows.net
python scripts/apply_sql.py          # creates schemas, tables, procedures, views
```

Grant the function access (it needs the `dw` schema to exist first): portal → your database →
Query editor (sign in with Entra) → run the four lines the deploy script printed
(`CREATE USER [func-…] FROM EXTERNAL PROVIDER` …). Then load history:

```bash
python scripts/backfill.py           # ~3 years, month by month (resumable)
```

Then in the Query editor:

```sql
EXEC dw.usp_refresh_sla_targets;   -- derive targets from history
EXEC dw.usp_apply_sla;             -- stamp every request
EXEC dw.usp_rebuild_backlog @full = 1;
```

Run `sql/99_checks.sql` and screenshot the results for this README.

**5. Deploy the function**

```bash
func azure functionapp publish <func-app-name>
```

It now runs daily at 10:00 UTC (3–4 AM in Edmonton, after the City's nightly refresh).
To trigger it by hand: portal → function app → `ingest_311_now` → *Get function URL* → `POST` it.

**6. Watch it.** Function app → Monitor shows each run; `etl.load_log` records rows inserted,
updated and rejected.

### Troubleshooting

| Symptom | Fix |
|---|---|
| `Login failed for user '<token-identified principal>'` | The grant in step 4 not done, or the user name doesn't match the function app name. |
| `Cannot open server ... client IP` | Add your current IP in the SQL server's Networking page (it changes on campus/home Wi-Fi). |
| `Can't open lib 'ODBC Driver 18 for SQL Server'` locally | Install ODBC Driver 18 (link above). |
| Database seems slow on first query | Serverless auto-pause: the first connection wakes it (~1 min). The retry handles it. |
| HTTP 429 from the API | Get a free Socrata app token and set `SODA_APP_TOKEN`. |

## Roadmap

- [x] **Phase 1:** daily Azure pipeline, raw zone, star schema, SLA targets, backlog snapshots, DQ checks (live Dec 2026)
- [ ] **Phase 2:** Power BI report: Overview · Wards & neighbourhoods · Service performance (SLA %, median days, backlog) · Seasonality, with DAX measures (SLA %, median days to close, MoM change, backlog)
- [ ] **Phase 3:** weekly demand forecast per category vs seasonal-naive baseline (MAPE); LightGBM SLA-breach model with SHAP; scores written back to SQL for Power BI
- [ ] **Phase 4:** one-page recommendations memo for an operations manager
- [ ] CI: GitHub Actions running tests + SQL lint on every push

## Data and licence

Data: City of Edmonton Open Data, *311 Requests*, under the City of Edmonton Open Data Terms
of Use. Locations are published at neighbourhood/ward level only; no personal information is
collected or stored. Code: MIT.