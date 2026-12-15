-- Least-privilege roles for Club events. Run once on the primary as postgres:
--   psql -v admin_pw=... -v rw_pw=... -v ro_pw=... -v repl_pw=... -f roles.sql
-- credcheck (shared_preload_libraries) rejects any password shorter than 14
-- characters, without a digit, upper- and lower-case letter, or containing
-- the user name, so weak passwords fail right here.
SET password_encryption = 'scram-sha-256';
CREATE EXTENSION IF NOT EXISTS credcheck;

CREATE ROLE admin      LOGIN PASSWORD :'admin_pw' CREATEROLE CREATEDB;
CREATE ROLE app_rw     LOGIN PASSWORD :'rw_pw'    CONNECTION LIMIT 50;
CREATE ROLE app_ro     LOGIN PASSWORD :'ro_pw'    CONNECTION LIMIT 10;
CREATE ROLE replicator LOGIN REPLICATION PASSWORD :'repl_pw' CONNECTION LIMIT 5;

CREATE DATABASE club_events OWNER admin;
REVOKE ALL ON DATABASE club_events FROM PUBLIC;
GRANT CONNECT ON DATABASE club_events TO app_rw, app_ro;

\connect club_events
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
-- The app creates its single table on startup, so app_rw may CREATE in public
-- but cannot create roles, databases or touch other databases.
GRANT USAGE, CREATE ON SCHEMA public TO app_rw;
GRANT USAGE ON SCHEMA public TO app_ro;
ALTER DEFAULT PRIVILEGES FOR ROLE app_rw IN SCHEMA public GRANT SELECT ON TABLES TO app_ro;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO app_ro;
