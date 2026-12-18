-- The word filter also catches stretched spellings ("fuuuck", "niggaaa").
-- It squeezes runs of 3 or more of the same character two ways (to one, and to two), so a word with a real
-- double letter still matches, and checks each version. Normal words never repeat a letter 3 times, and
-- 2-letter doubles are left alone, so words like "Niigata" or "balloon" are not touched.
-- Also: a loose rule whose pattern has no a-z/0-9 left after cleaning (all Devanagari, say) can never match;
-- before this it matched every comment.
create or replace function comments_private.word_check(p_body text)
returns text language sql stable set search_path = '' as $$
  with b as (
    select lower(p_body) as l, comments_private.norm(p_body) as n
  ), v as (
    select l, n,
      regexp_replace(l, '(.)\1{2,}', '\1', 'g')   as l1, regexp_replace(l, '(.)\1{2,}', '\1\1', 'g') as l2,
      regexp_replace(n, '(.)\1{2,}', '\1', 'g')   as n1, regexp_replace(n, '(.)\1{2,}', '\1\1', 'g') as n2
    from b
  )
  select min(r.kind) from comments_private.word_rules r cross join v
  cross join lateral (select comments_private.norm(r.pattern) as np,
                             '\m' || regexp_replace(lower(r.pattern), '([^a-z0-9 ])', '\\\1', 'g') || '\M' as re) p
  where case when r.loose
          then p.np <> '' and (v.n like '%' || p.np || '%' or v.n1 like '%' || p.np || '%' or v.n2 like '%' || p.np || '%')
          else (v.l ~ p.re or v.l1 ~ p.re or v.l2 ~ p.re)
        end;
$$;
