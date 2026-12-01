BEGIN;

-- The server supplies the authenticated user's ID. Only the service role may call
-- this read, which also resolves the public display fields from auth.users.
CREATE FUNCTION public.session_chat_room_page(p_user_id uuid, p_offset bigint, p_limit integer)
RETURNS TABLE (
  session_id uuid, campaign_id uuid, workspace_id uuid, campaign_name text,
  started_at timestamptz, ended_at timestamptz, can_send boolean,
  latest_at timestamptz, latest jsonb, members jsonb, unread_count bigint,
  sender_profile jsonb
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  WITH page AS MATERIALIZED (
    SELECT s.id, p.campaign_id, s.workspace_id, s.start_time, s.end_time, p.left_at,
           coalesce(p.chat_last_read_at, p.joined_at) AS read_since,
           m.id AS message_id, coalesce(m.created_at, s.end_time, s.start_time) AS latest_at,
           p.last_seen_at
    FROM public.session_participants p
    JOIN public.sessions s ON s.id = p.session_id
    LEFT JOIN LATERAL (
      SELECT msg.id, msg.created_at FROM public.session_chat_messages msg
      WHERE msg.session_id = s.id
      ORDER BY msg.created_at DESC, msg.id DESC LIMIT 1
    ) m ON true
    WHERE p.user_id = p_user_id AND public.can_view_campaign(p.campaign_id, p_user_id)
    ORDER BY (s.end_time IS NULL) DESC, latest_at DESC, p.last_seen_at DESC, s.id
    LIMIT least(greatest(p_limit, 0), 31) OFFSET greatest(p_offset, 0)
  )
  SELECT p.id, p.campaign_id, p.workspace_id, coalesce(nullif(c.title,''), nullif(c.name,''), 'Campaign'),
         p.start_time, p.end_time, p.end_time IS NULL AND p.left_at IS NULL, p.latest_at,
         to_jsonb(msg), directory.members,
         (SELECT count(*) FROM public.session_chat_messages unread
          WHERE unread.session_id = p.id AND unread.sender_user_id <> p_user_id
            AND unread.created_at > p.read_since),
         jsonb_build_object('full_name', sender.raw_user_meta_data->'full_name',
           'name', sender.raw_user_meta_data->'name', 'display_name', sender.raw_user_meta_data->'display_name',
           'avatar_url', sender.raw_user_meta_data->'avatar_url', 'picture', sender.raw_user_meta_data->'picture',
           'emailName', split_part(sender.email, '@', 1))
  FROM page p
  LEFT JOIN public.campaigns c ON c.id = p.campaign_id
  LEFT JOIN public.session_chat_messages msg ON msg.id = p.message_id
  LEFT JOIN auth.users sender ON sender.id = msg.sender_user_id
  CROSS JOIN LATERAL (
    SELECT jsonb_agg(jsonb_build_object(
      'id', member.user_id, 'role', member.role, 'isPresent', member.left_at IS NULL AND p.end_time IS NULL,
      'full_name', u.raw_user_meta_data->'full_name', 'name', u.raw_user_meta_data->'name',
      'display_name', u.raw_user_meta_data->'display_name', 'avatar_url', u.raw_user_meta_data->'avatar_url',
      'picture', u.raw_user_meta_data->'picture', 'emailName', split_part(u.email, '@', 1)
    ) ORDER BY member.joined_at, member.id) AS members
    FROM public.session_participants member LEFT JOIN auth.users u ON u.id = member.user_id
    WHERE member.session_id = p.id
  ) directory
  ORDER BY (p.end_time IS NULL) DESC, p.latest_at DESC, p.last_seen_at DESC, p.id
$$;
REVOKE ALL ON FUNCTION public.session_chat_room_page(uuid,bigint,integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.session_chat_room_page(uuid,bigint,integer) TO service_role;
COMMIT;
