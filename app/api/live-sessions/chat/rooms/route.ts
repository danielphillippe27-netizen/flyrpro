import { NextRequest } from 'next/server';
import { resolveUserFromRequest } from '@/app/api/_utils/request-user';
import { createAdminClient } from '@/lib/supabase/server';
import {
  CHAT_ROOM_PAGE_SIZE,
  MessageRow,
  participantDisplayName,
  SessionChatError,
  errorResponse,
  serializeMessage,
} from '@/app/api/live-sessions/chat/_lib/session-chat';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

type DisplayFields = Record<string, unknown> & { emailName: string | null };
type RoomRow = {
  session_id: string;
  campaign_id: string;
  workspace_id: string | null;
  campaign_name: string;
  started_at: string;
  ended_at: string | null;
  can_send: boolean;
  latest_at: string;
  latest: MessageRow | null;
  sender_profile: DisplayFields;
  members: Array<DisplayFields & { id: string; role: string; isPresent: boolean }>;
  unread_count: number;
};

function avatarUrl(profile: DisplayFields) {
  const value = profile.avatar_url ?? profile.picture;
  return typeof value === 'string' ? value : null;
}

function decodeRoomCursor(value: string | null) {
  if (!value) return 0;
  try {
    const offset = Number(Buffer.from(value, 'base64url').toString('utf8'));
    if (!Number.isSafeInteger(offset) || offset < 0) throw new Error('bad cursor');
    return offset;
  } catch {
    throw new SessionChatError('Invalid pagination cursor.', 400);
  }
}

export async function GET(request: NextRequest) {
  try {
    const user = await resolveUserFromRequest(request);
    if (!user) throw new SessionChatError('Unauthorized', 401);
    const offset = decodeRoomCursor(request.nextUrl.searchParams.get('cursor'));
    const admin = createAdminClient();
    const { data, error } = await admin.rpc('session_chat_room_page', {
      p_user_id: user.id,
      p_offset: offset,
      p_limit: CHAT_ROOM_PAGE_SIZE + 1,
    });
    if (error) throw new SessionChatError('Unable to load team chats.', 500, error);
    const rows = (data ?? []) as RoomRow[];
    const page = rows.slice(0, CHAT_ROOM_PAGE_SIZE);
    const rooms = await Promise.all(page.map(async (room) => ({
      sessionId: room.session_id,
      campaignId: room.campaign_id,
      workspaceId: room.workspace_id,
      campaignName: room.campaign_name,
      startedAt: room.started_at,
      endedAt: room.ended_at,
      isActive: room.ended_at === null,
      canSend: room.can_send,
      participants: room.members.map((member) => {
        const name = member.full_name ?? member.name ?? member.display_name;
        return {
          id: member.id,
          name: typeof name === 'string' && name.trim() ? name.trim() : member.emailName || 'Teammate',
          avatarUrl: avatarUrl(member),
          role: member.role,
          isPresent: member.isPresent,
        };
      }),
      participantCount: room.members.length,
      latestMessage: room.latest ? await serializeMessage(admin, room.latest, {
        id: room.latest.sender_user_id,
        name: participantDisplayName(room.sender_profile.emailName, room.sender_profile),
        avatarUrl: avatarUrl(room.sender_profile),
      }) : null,
      latestMessageAt: room.latest_at,
      unreadCount: room.unread_count,
    })));
    const hasMore = rows.length > CHAT_ROOM_PAGE_SIZE;

    return Response.json({
      rooms,
      nextCursor: hasMore ? Buffer.from(String(offset + CHAT_ROOM_PAGE_SIZE)).toString('base64url') : null,
    });
  } catch (error) {
    return errorResponse(error);
  }
}
