-- A moderator's or admin's MOD / ADMIN tag now shows on every profile of their account, not only the main one.
CREATE OR REPLACE FUNCTION comments_private.render(p_ids bigint[], p_uid text)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  select coalesce(jsonb_agg(x.item order by x.ord), '[]'::jsonb) from (
    select t.ord, jsonb_build_object(
      'id', c.id,
      'parent_id', c.parent_id,
      'subject_key', c.subject_key,
      'body', c.body,
      'gif_url', c.gif_url,
      'is_spoiler', c.is_spoiler,
      'pinned', c.pinned,
      'score', c.vote_score,
      'reply_count', c.reply_count,
      'created_at', c.created_at,
      'edited_at', c.edited_at,
      'mine', c.user_key = p_uid,
      'my_vote', coalesce(v.value, 0),
      'author', jsonb_build_object(
        'name', case when un.username is not null
                          and exists (select 1 from sync_api.viewer_profiles x where x.user_key = c.user_key)
                     then un.username else '[deleted user]' end,
        'avatar', vp.avatar,
        'photo_url', vp.photo_url),
      'badge', case when ar.role in ('mod', 'admin') then ar.role end
    ) as item
    from unnest(p_ids) with ordinality as t(id, ord)
    join comments_private.comments c on c.id = t.id
    left join sync_api.viewer_profiles vp on vp.user_key = c.user_key and vp.profile_id = 'default'
    left join comments_private.account_roles ar on ar.user_key = c.user_key
    left join comments_private.usernames un on un.user_key = c.user_key
    left join comments_private.votes v on v.comment_id = c.id and v.user_key = p_uid
  ) x;
$function$
;
