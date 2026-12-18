-- A loose rule that has no a-z or 0-9 in it (Japanese, Devanagari...) is now matched as plain text inside the
-- comment. Japanese has no spaces between words, so whole-word matching can never find one, and the usual
-- letters-only cleaning would leave such a pattern empty (018 made that match nothing). Ordinary loose
-- rules, and whole-word rules, work as before; stretched spellings are still squeezed first.
-- Text is folded with NFKC first, so fullwidth and compatibility forms (ｓｈｉｔ) read as plain letters.
-- MATERIALIZED: without it Postgres 17 re-does the squeezing once per rule, which made a 250-letter comment take
-- seconds. Postgres 18 happened to cope, but a function should not depend on that.
create or replace function comments_private.word_check(p_body text)
returns text language sql stable set search_path = '' as $$
  with b as materialized (
    select lower(normalize(p_body, nfkc)) as l, comments_private.norm(normalize(p_body, nfkc)) as n
  ), v as materialized (
    select l, n,
      regexp_replace(l, '(.)\1{2,}', '\1', 'g')   as l1, regexp_replace(l, '(.)\1{2,}', '\1\1', 'g') as l2,
      regexp_replace(n, '(.)\1{2,}', '\1', 'g')   as n1, regexp_replace(n, '(.)\1{2,}', '\1\1', 'g') as n2
    from b
  )
  select min(r.kind) from comments_private.word_rules r cross join v
  cross join lateral (select comments_private.norm(r.pattern) as np, lower(r.pattern) as lp,
                             '\m' || regexp_replace(lower(r.pattern), '([^a-z0-9 ])', '\\\1', 'g') || '\M' as re) p
  where length(btrim(r.pattern)) > 0
    and case when r.loose
          then case when p.np <> ''
                 then (v.n like '%' || p.np || '%' or v.n1 like '%' || p.np || '%' or v.n2 like '%' || p.np || '%')
                 else position(p.lp in v.l) > 0
               end
          else (v.l ~ p.re or v.l1 ~ p.re or v.l2 ~ p.re)
        end;
$$;
