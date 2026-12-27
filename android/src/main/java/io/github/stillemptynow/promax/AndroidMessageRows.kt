package io.github.stillemptynow.promax

import org.json.JSONArray
import org.json.JSONObject

internal data class MessageReplyReference(val id: Long?,val chat: Long?,val ambiguousChat:Boolean=false)

internal object AndroidMessageRows {
    private fun replyReference(link: JSONObject, quoted: JSONObject?):MessageReplyReference {
        val explicit=deletionMessageId(link.opt("messageId"))
        val nested=deletionMessageId(quoted?.opt("id"))
        val directChat=link.wireLong("chatId")?.takeIf { it!=0L }
        val nestedChat=quoted?.wireLong("chatId")?.takeIf { it!=0L }
        val validID=(!link.has("messageId") || explicit!=null) &&
            (quoted?.has("id")!=true || nested!=null) &&
            (explicit==null || nested==null || explicit==nested)
        val validChat=(!link.has("chatId") || directChat!=null) &&
            (quoted?.has("chatId")!=true || nestedChat!=null) &&
            (directChat==null || nestedChat==null || directChat==nestedChat)
        return MessageReplyReference(
            (explicit?:nested).takeIf { validID && validChat },
            (directChat?:nestedChat).takeIf { validChat },
            ambiguousChat=!validChat
        )
    }

    /** Display scope is separate from delivery/read proof. A legitimate
     * system event can have no sender, but contradictory scope, noncanonical
     * identifiers, errored rows and unsupported item types aren't rendered. */
    fun parse(row:JSONObject,scope:ReceiptScope,proof:ReceiptScope?=null,kind:String="REGULAR"):Line? {
        if (!messageScopeMatches(row,scope.chat) || !messageKindMatches(row,kind) ||
            row.opt("status")=="REMOVED" || scope.owner<=0L) return null
        val id=deletionMessageId(row.opt("id")) ?: return null
        if (row.has("messageId") && deletionMessageId(row.opt("messageId"))!=id) return null
        val time=row.wireLong("time")?.takeIf { it in 1L..MAX_MESSAGE_TIME } ?: return null
        val sender=if (row.has("sender")) row.wireLong("sender")?.takeIf { it>=0L } ?: return null else 0L
        val fire=if (row.isNull("delayedAttributes")) 0L else {
            val attributes=row.optJSONObject("delayedAttributes") ?: return null
            if (attributes.hasWireError()) return null
            attributes.wireLong("timeToFire")?.takeIf { it in 1L..MAX_MESSAGE_TIME } ?: return null
        }
        if ((kind=="REGULAR" && fire!=0L) || (kind=="DELAYED" && fire==0L)) return null
        val link=row.optJSONObject("link")
        val quoted=link?.optJSONObject("message")
        val rawQuote=quoted?.opt("text") as? String
        val reply=link?.takeIf { it.opt("type")=="REPLY" }?.let { replyReference(it,quoted) }
        val quote=when(link?.opt("type")) {
            "REPLY" -> if (quoted?.opt("status")=="REMOVED") "Сообщение недоступно" else rawQuote
            "FORWARD" -> rawQuote // independent forwarded content, not a reply cache
            else -> null
        }
        // The author is metadata of a proven same-chat reply, not the sender
        // of the current row. A forwarded/unknown/cross-chat copy cannot
        // establish that participant's identity in this chat.
        val quoteSender=if (quote!=null && reply?.id!=null && !reply.ambiguousChat &&
            (reply.chat?:scope.chat)==scope.chat && quoted?.opt("status")!="REMOVED" &&
            quoted?.hasWireError()==false) quoted?.wireLong("sender")?.takeIf { it>0L } else null
        val text=(row.opt("text") as? String).orEmpty().ifBlank { "Вложение или событие" }
        val editable=row.opt("text") is String && listOf("attaches","elements").all {
            !row.has(it) || row.optJSONArray(it)?.length()==0
        }
        return Line(id.toString(),sender,time,text,quote,editable,
            row.optJSONArray("elements")?:JSONArray(),fire,proof?.takeIf { it==scope },
            strictRegularPayload=AndroidDeletionWire.regularShape(row),displayScope=scope,replyReference=reply,quoteSender=quoteSender)
    }

    /** An explicit reference to an unestablished other chat does not get
     * falsely attributed to this chat. Unknown or contradictory reply IDs
     * within an affected known chat cannot prove that the copied text survives. */
    fun redactQuote(row:Line,chat:Long,knownChat:(Long)->Boolean,visible:(Long,Long?)->Boolean):Line {
        val reference=row.replyReference ?: return row
        if (row.quote==null) return row
        // An explicitly contradictory/malformed source chat cannot safely
        // inherit the surrounding room. Its copied quote is unavailable.
        if (reference.ambiguousChat) return row.copy(quote="Сообщение недоступно",quoteSender=null)
        val target=reference.chat?:chat
        if (target!=chat && !knownChat(target)) return row
        return if (visible(target,reference.id)) row else row.copy(quote="Сообщение недоступно",quoteSender=null)
    }
}
