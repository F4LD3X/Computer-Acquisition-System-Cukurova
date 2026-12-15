-- tüm kurulum: psql -U postgres -d computer_acquisition_db -f install.sql
\set ON_ERROR_STOP on
\ir 01_schema.sql
\ir 02_functions_triggers.sql
\ir 03_sample_data.sql
