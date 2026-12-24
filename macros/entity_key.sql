{# One key per company, so "Gate.io" (label seed) and "gate-io" (Arkham id) match. #}
{% macro entity_key(column) -%}
regexp_replace(lower({{ column }}), r'[^a-z0-9]', '')
{%- endmacro %}
