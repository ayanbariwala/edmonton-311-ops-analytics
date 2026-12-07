-- Layers:
--   stg  raw text exactly as received from the API (one batch per load)
--   dw   cleaned star schema (dimensions + facts) that Power BI and the models read
--   etl  load bookkeeping
--   rpt  views that answer the business questions directly
IF SCHEMA_ID('stg') IS NULL EXEC('CREATE SCHEMA stg');
GO
IF SCHEMA_ID('dw') IS NULL EXEC('CREATE SCHEMA dw');
GO
IF SCHEMA_ID('etl') IS NULL EXEC('CREATE SCHEMA etl');
GO
IF SCHEMA_ID('rpt') IS NULL EXEC('CREATE SCHEMA rpt');
GO
