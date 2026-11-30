-- The tracking may never hold a touch from a withdrawn consent period (qa_consent_violations).
select * from {{ ref('qa_consent_violations') }}
