import ujson

from houdini import handlers
from houdini.clock import client_now
from houdini.data import db
from houdini.data.penguin import CfcDonation
from houdini.handlers import XTPacket

DefaultPartyCookie = {
    'msgViewedArray': [0] * 10,
    'communicatorMsgArray': [0] * 5,
    'questTaskStatus': [0] * 10
}


@handlers.handler(XTPacket('party', 'partycookie'))
async def handle_party_cookie(p):
    cookie = await p.server.redis.hget('partycookie', p.id)
    if cookie is None:
        cookie = ujson.dumps(DefaultPartyCookie)
        await p.server.redis.hset('partycookie', p.id, cookie)
    else:
        cookie = cookie.decode('utf-8')
    await p.send_xt('partycookie', cookie)

    settings = party_service(p.server.config)
    if settings is not None:
        await p.send_xt('partyservice', settings)


def party_service(config):
    """What the automated parties (2015 on) wait for: the party's length and its current day.

    Day 0 is the start date, and their calendars unlock an entry once its day is reached.
    """
    if config.party_start is None:
        return None
    day = (client_now(config).date() - config.party_start).days
    return ujson.dumps({'partySettings': {'numOfDaysInParty': config.party_days,
                                          'unlockDayIndex': max(day, 0)}})


@handlers.handler(XTPacket('party', 'cfcglobaltotal'))
async def handle_cfc_global_total(p):
    total = await db.select([db.func.sum(CfcDonation.coins)]).gino.scalar()
    await p.send_xt('cfcglobaltotal', int(total or 0))


@handlers.handler(XTPacket('party', 'cfcstationdonate'))
async def handle_cfc_station_donate(p, coins: int):
    # The client has already shown the donation, so it always gets its balance back.
    if 0 < coins <= p.coins:
        await p.update(coins=p.coins - coins).apply()
        await CfcDonation.create(penguin_id=p.id, coins=coins, charity=0)
    await p.send_xt('cfcstationdonate', p.coins)


@handlers.handler(XTPacket('party', 'msgviewed'))
@handlers.depends_on_packet(XTPacket('party', 'partycookie'))
async def handle_party_message_viewed(p, message_index: int):
    cookie = await p.server.redis.hget('partycookie', p.id)
    cookie = ujson.loads(cookie)

    cookie['msgViewedArray'][message_index] = 1

    await p.server.redis.hset('partycookie', p.id, ujson.dumps(cookie))


@handlers.handler(XTPacket('party', 'qcmsgviewed'))
@handlers.depends_on_packet(XTPacket('party', 'partycookie'))
async def handle_party_communicator_message_viewed(p, message_index: int):
    cookie = await p.server.redis.hget('partycookie', p.id)
    cookie = ujson.loads(cookie)

    cookie['communicatorMsgArray'][message_index] = 1

    await p.server.redis.hset('partycookie', p.id, ujson.dumps(cookie))


@handlers.handler(XTPacket('party', 'qtaskcomplete'))
@handlers.depends_on_packet(XTPacket('party', 'partycookie'))
async def handle_party_task_complete(p, task_index: int):
    cookie = await p.server.redis.hget('partycookie', p.id)
    cookie = ujson.loads(cookie)

    cookie['questTaskStatus'][task_index] = 1

    await p.server.redis.hset('partycookie', p.id, ujson.dumps(cookie))


@handlers.handler(XTPacket('party', 'qtupdate'))
@handlers.depends_on_packet(XTPacket('party', 'partycookie'))
@handlers.cooldown(5)
async def handle_party_task_update(p, coins: int):
    coins = min(coins, 10)
    await p.update(coins=p.coins + coins).apply()
    await p.send_xt('qtupdate', p.coins)
