package io.github.stillemptynow.promax

import org.json.JSONObject

/** Synthetic cross-platform screenshot dataset. Only the network-disabled screenshots source set compiles it. */
internal fun sharedConversationParityFixture(): OfflineUiSnapshot {
    val now=1767268800000L
    val owner=1L
    val peer=2L
    val room=41L
    val scope=ReceiptScope(owner,0,room)
    fun row(id:Long, at:Long, author:Long, text:String, quote:String?=null): Line {
        val fields=JSONObject().put("id",id).put("time",at).put("sender",author).put("chatId",room).put("text",text)
        val ack=if (author==owner) checkNotNull(scope.confirmed(fields,JSONObject().put("chatId",room))) else null
        if (quote!=null) fields.put("link",JSONObject().put("type","REPLY").put("chatId",room)
            .put("message",JSONObject().put("id",108L).put("sender",peer).put("text",quote)))
        val parsed=checkNotNull(AndroidMessageRows.parse(fields,scope,ack))
        // Fail closed on fixture drift before rendering the screenshot. In
        // particular a missing wire text would otherwise render as an event.
        check(parsed.text==text && parsed.quote==quote && parsed.quoteSender==(if (quote==null) null else peer)) {
            "Parity fixture message $id lost text or reply metadata"
        }
        return parsed.copy(editable=false)
    }
    val lines=listOf(
        row(96,now-390000,2,"Всё в силе на сегодня?"),
        row(97,now-345000,1,"Да, давай как договорились."),
        row(98,now-300000,2,"Отлично :)"),
        row(99,now-220000,2,"Я буду дома."),
        row(100,now-170000,1,"Напишу, когда поеду."),
        row(101,now,2,"Привет! Ты уже вышел?"),
        row(102,now+30000,1,"Привет :)"),
        row(103,now+40000,1,"Да, еду"),
        row(104,now+60000,2,"Не спеши"),
        row(105,now+70000,2,"Я как раз чай поставила"),
        row(106,now+100000,1,"По дороге заберу заказ"),
        row(107,now+140000,2,"Хорошо"),
        row(108,now+160000,2,"Напиши, когда будешь рядом"),
        row(109,now+200000,1,"Буду минут через пять","Напиши, когда будешь рядом"),
        row(110,now+235000,2,"Окей"),
        row(111,now+280000,1,"Я уже возле дома"),
        row(112,now+320000,2,"Сейчас выйду"),
        row(113,now+330000,2,"Подожди у входа"),
        row(114,now+350000,1,"Хорошо, жду"),
        row(115,now+380000,1,"До встречи!")
    )
    val fields=JSONObject().put("id",room).put("type","DIALOG")
        .put("participants",JSONObject().put(owner.toString(),now+380000).put(peer.toString(),now+300000))
    val read=checkNotNull(PeerReceipt.snapshot(scope,fields,null))
    return OfflineUiSnapshot(stage=Stage.READY,viewer=owner,names=mapOf(owner to "Алекс",peer to "Алиса"),
        rooms=listOf(Room(room,"Алиса",lines.last().text,lines.last().time,false,peer,receipt=read,folderType="DIALOG")),
        history=mapOf(room to lines),openRoom=room)
}
