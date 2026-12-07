"""Azure Functions app (Python v2 programming model).

* ingest_311_daily - timer trigger, runs the incremental load every day.
* ingest_311_now   - HTTP trigger (function key required) to run the same load on demand.
"""

import json
import logging

import azure.functions as func

from pipeline.run import run_incremental

app = func.FunctionApp()


# Schedule is an NCRONTAB expression (sec min hour day month weekday) in UTC, read from the
# INGEST_SCHEDULE app setting. Default 10:00 UTC = 3-4 AM Edmonton, after the City's nightly refresh.
@app.timer_trigger(schedule="%INGEST_SCHEDULE%", arg_name="timer", run_on_startup=False, use_monitor=True)
def ingest_311_daily(timer: func.TimerRequest) -> None:
    if timer.past_due:
        logging.warning("Timer is past due; running now.")
    summary = run_incremental()
    logging.info("311 ingest summary: %s", json.dumps(summary, default=str))


@app.route(route="ingest", methods=["POST"], auth_level=func.AuthLevel.FUNCTION)
def ingest_311_now(req: func.HttpRequest) -> func.HttpResponse:
    try:
        summary = run_incremental()
    except Exception as exc:  # surface the error to the caller, full trace goes to App Insights
        logging.exception("Manual ingest failed")
        return func.HttpResponse(json.dumps({"error": repr(exc)}), status_code=500, mimetype="application/json")
    return func.HttpResponse(json.dumps(summary, default=str), mimetype="application/json")
