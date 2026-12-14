"""Create an activated, approved penguin without the dash web panel.

    python -m houdini.adduser --database-url postgresql://... USERNAME [--color N]

The password is read from stdin (or prompted for), never from argv, so it
does not end up in shell history or the process list.
"""
import argparse
import asyncio
import getpass
import sys

import bcrypt

from houdini.crypto import Crypto
from houdini.data import db
from houdini.data.item import PenguinItem
from houdini.data.mail import PenguinPostcard
from houdini.data.penguin import Penguin

# Must match dash's STATIC_KEY: the client hashes with it before sending.
STATIC_KEY = 'houdini'
WELCOME_POSTCARD = 125


def hash_password(password):
    password = Crypto.hash(password).upper()
    password = Crypto.get_login_hash(password, rndk=STATIC_KEY)
    return bcrypt.hashpw(password.encode('utf-8'), bcrypt.gensalt(12)).decode('utf-8')


async def main(args):
    # The AS3 client refuses names under 4 characters at its login screen.
    if not 4 <= len(args.username) <= 12 or not args.username.isalnum():
        sys.exit('username must be 4-12 letters or digits')

    password = sys.stdin.readline().rstrip('\n') if not sys.stdin.isatty() else getpass.getpass()
    if len(password) < 4:
        sys.exit('password must be at least 4 characters')

    await db.set_bind(args.database_url)

    if await Penguin.query.where(Penguin.username == args.username.lower()).gino.first():
        sys.exit(f'penguin {args.username} already exists')

    approved = {f'approval_{lang}': True for lang in ('en', 'pt', 'fr', 'es', 'de', 'ru')}
    penguin = await Penguin.create(username=args.username.lower(), nickname=args.username.title(),
                                   password=hash_password(password), email=args.email,
                                   color=args.color, active=True, **approved)
    await PenguinItem.create(penguin_id=penguin.id, item_id=args.color)
    await PenguinPostcard.create(penguin_id=penguin.id, sender_id=None, postcard_id=WELCOME_POSTCARD)

    print(f'created {penguin.nickname} (id {penguin.id})')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description='Create a Houdini penguin')
    parser.add_argument('username')
    parser.add_argument('--color', type=int, default=1, help='Starting color item id (1-13)')
    parser.add_argument('--email', default='penguin@localhost')
    parser.add_argument('--database-url', required=True)
    asyncio.run(main(parser.parse_args()))
