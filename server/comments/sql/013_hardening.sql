-- Found by the pre-merge audit.

-- 1. A comment made only of newlines, tabs or blank-looking characters counted as text.
--    Trim every kind of whitespace (and the invisible fillers) from both ends, not just spaces.
create or replace function comments_private.clean_body(p_text text)
returns text language sql immutable set search_path = '' as $$
  select regexp_replace(regexp_replace(regexp_replace(regexp_replace(
    p_text, '[\u0001-\u0008\u000b\u000c\u000e-\u001f\u007f\u200b-\u200f\u202a-\u202e\u2060-\u2064\u2066-\u2069\ufeff]', '', 'g'),
    '\r\n?', E'\n', 'g'), '\n{3,}', E'\n\n', 'g'),
    '^[\s\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\u115f\u1160\u3164\u2800]+|[\s\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\u115f\u1160\u3164\u2800]+$', '', 'g');
$$;

-- 2. Ids and numbers had no length limit, so anyone could open threads with 40-digit ids.
create or replace function comments_private.valid_subject(p_subject text)
returns boolean language sql immutable set search_path = '' as $$
  select p_subject ~ '^(mal:[0-9]{1,9}:(ep|ch):[0-9]{1,6}(\.[0-9]{1,3})?|tmdb:tv:[0-9]{1,9}:s[0-9]{1,4}e[0-9]{1,5}|tmdb:movie:[0-9]{1,9})$';
$$;

notify pgrst, 'reload schema';
