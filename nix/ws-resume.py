"""WebSocket-to-TCP bridge whose game sessions survive the browser dropping.

websockify ties one TCP connection to one WebSocket, so a laptop lid or a
flaky link ends the Houdini session. Here the TCP side lives in a session that
outlasts its WebSocket for a grace period; the page reconnects with the
session id and both ends replay whatever the other did not acknowledge.

Wire format, per WebSocket:
  client -> server, first frame (text): {"sid": <id or null>, "rx": <bytes received>}
  server -> client, reply (text):       {"sid": <id>, "rx": <bytes received>} or {"error": "expired"}
  then binary frames carry game bytes; text frames {"ack": n} trim the peer's
  replay buffer and double as a keepalive.
"""
import argparse
import asyncio
import json
import logging
import secrets

from websockets.asyncio.server import serve
from websockets.exceptions import ConnectionClosed

log = logging.getLogger('ws-resume')
MAX_BUFFER = 8 * 1024 * 1024
ACK_INTERVAL = 5


class Session:
    def __init__(self, sid, reader, writer):
        self.sid = sid
        self.reader = reader
        self.writer = writer
        self.out = bytearray()  # sent to the client, not yet acknowledged
        self.out_base = 0       # stream offset of self.out[0]
        self.received = 0       # bytes from the client written to TCP
        self.ws = None
        self.expiry = None
        self.alive = True

    @property
    def out_total(self):
        return self.out_base + len(self.out)

    def trim(self, acked):
        drop = max(0, min(acked, self.out_total) - self.out_base)
        del self.out[:drop]
        self.out_base += drop


class Bridge:
    def __init__(self, target_host, target_port, grace):
        self.target = (target_host, target_port)
        self.grace = grace
        self.sessions = {}

    async def pump_tcp(self, session):
        """Houdini -> client, buffered so a reconnect can replay it."""
        try:
            while True:
                data = await session.reader.read(65536)
                if not data:
                    break
                session.out += data
                if len(session.out) > MAX_BUFFER:
                    log.warning('%s: replay buffer overflowed, ending session', session.sid)
                    break
                if session.ws is not None:
                    try:
                        await session.ws.send(bytes(data))
                    except ConnectionClosed:
                        pass
        finally:
            await self.end(session)

    async def end(self, session):
        if not session.alive:
            return
        session.alive = False
        self.sessions.pop(session.sid, None)
        if session.expiry:
            session.expiry.cancel()
        session.writer.close()
        if session.ws is not None:
            try:
                await session.ws.send(json.dumps({'closed': True}))
                await session.ws.close()
            except ConnectionClosed:
                pass
        log.info('%s: session ended', session.sid)

    async def expire(self, session):
        await asyncio.sleep(self.grace)
        log.info('%s: no reconnect within %ss', session.sid, self.grace)
        await self.end(session)

    async def acks(self, session, ws):
        while session.ws is ws:
            await asyncio.sleep(ACK_INTERVAL)
            # Sent even when unchanged: the page treats silence as a dead link.
            try:
                await ws.send(json.dumps({'ack': session.received}))
            except ConnectionClosed:
                return

    async def handle(self, ws):
        try:
            hello = json.loads(await asyncio.wait_for(ws.recv(), 10))
        except (asyncio.TimeoutError, ConnectionClosed, ValueError, TypeError):
            return
        sid = hello.get('sid') if isinstance(hello, dict) else None

        if sid:
            session = self.sessions.get(sid)
            if session is None or not session.alive:
                await ws.send(json.dumps({'error': 'expired'}))
                return
            if session.expiry:
                session.expiry.cancel()
                session.expiry = None
            old, session.ws = session.ws, None
            if old is not None:
                # Detached first, so its handler does not start an expiry.
                await old.close()
            log.info('%s: resumed', sid)
        else:
            try:
                reader, writer = await asyncio.open_connection(*self.target)
            except OSError as error:
                log.warning('cannot reach %s:%s: %s', *self.target, error)
                return
            sid = secrets.token_urlsafe(18)
            session = Session(sid, reader, writer)
            self.sessions[sid] = session
            asyncio.create_task(self.pump_tcp(session))
            log.info('%s: new session', sid)

        rx = int(hello.get('rx') or 0)
        session.trim(rx)
        await ws.send(json.dumps({'sid': sid, 'rx': session.received}))
        # Snapshot and attach with no await between, so the TCP pump can neither
        # skip bytes nor send them ahead of the replay.
        replay = bytes(session.out[max(0, rx - session.out_base):])
        session.ws = ws
        if replay:
            await ws.send(replay)
        ack_task = asyncio.create_task(self.acks(session, ws))

        try:
            async for message in ws:
                if isinstance(message, bytes):
                    session.writer.write(message)
                    session.received += len(message)
                    await session.writer.drain()
                else:
                    control = json.loads(message)
                    if 'ack' in control:
                        session.trim(int(control['ack']))
                    if control.get('close'):
                        await self.end(session)
                        return
        except (ConnectionClosed, ConnectionError, ValueError):
            pass
        finally:
            ack_task.cancel()
            if session.ws is ws:
                session.ws = None
                if session.alive:
                    session.expiry = asyncio.create_task(self.expire(session))


async def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--listen', default='127.0.0.1')
    parser.add_argument('--port', type=int, required=True)
    parser.add_argument('--target-host', default='127.0.0.1')
    parser.add_argument('--target-port', type=int, required=True)
    parser.add_argument('--grace', type=int, default=600, help='Seconds a dropped session waits for its page')
    args = parser.parse_args()
    logging.basicConfig(level=logging.INFO, format='%(levelname)s %(message)s')

    bridge = Bridge(args.target_host, args.target_port, args.grace)
    async with serve(bridge.handle, args.listen, args.port, max_size=None, ping_interval=None):
        await asyncio.Future()


if __name__ == '__main__':
    asyncio.run(main())
