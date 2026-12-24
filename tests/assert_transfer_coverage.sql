-- warns when the fact table sees under half or over twice of what Arkham shows for a registry
-- company, on flows above $1m. See report_transfer_coverage.
{{ config(severity='warn') }}

select *
from {{ ref('report_transfer_coverage') }}
where (coalesce(arkham_inflow_usd, 0) > 1000000 and coalesce(inflow_coverage, 0) not between 0.5 and 2)
   or (coalesce(arkham_outflow_usd, 0) > 1000000 and coalesce(outflow_coverage, 0) not between 0.5 and 2)
