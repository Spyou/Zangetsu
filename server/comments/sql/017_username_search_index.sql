-- Staff search finds people by part of a name (ilike '%x%'), which scans every username.
-- A trigram index makes it fast however many people sign up. Safe to run twice.
create extension if not exists pg_trgm with schema public;
create index if not exists usernames_search_trgm on comments_private.usernames using gin (username public.gin_trgm_ops);
