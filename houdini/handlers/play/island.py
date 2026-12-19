"""What the island has switched on, from a file the world re-reads when it changes.

The file is written by whatever builds the media being served, so the two
cannot disagree: the party and its calendar, the rooms that are off and the
features that are off. It is looked at again each time a penguin joins the
world, which makes a switch take effect with no restart. With no file named,
or none there, the command line decides as it always did.
"""
import json
import os
from datetime import date

from houdini import handlers


@handlers.boot
async def island_load(server):
    config = server.config
    server.island_stamp = 0
    server.island_base = (config.party_start, config.party_days, config.client_years_back)
    server.rooms_off, server.features_off = set(), set()
    refresh(server)


def refresh(server):
    """Take the file's word if it changed since it was last read."""
    config = server.config
    if not config.island_file:
        return
    try:
        stamp = os.stat(config.island_file).st_mtime
    except OSError:
        stamp = None
    if stamp == server.island_stamp:
        return
    island = None
    if stamp is not None:
        try:
            with open(config.island_file) as f:
                island = json.load(f)
        except ValueError:
            # Caught mid-write or broken: keep what was in force and look again next time.
            server.logger.warning(f'Could not read {config.island_file}, keeping the island as it was')
            return
    server.island_stamp = stamp
    if island is None:
        config.party_start, config.party_days, config.client_years_back = server.island_base
        server.rooms_off, server.features_off = set(), set()
    else:
        event = island.get('event') or {}
        config.party_start = date.fromisoformat(event['start']) if event.get('start') else None
        config.party_days = int(event.get('days', 0))
        config.client_years_back = int(event.get('years_back', 0))
        server.rooms_off = set(island.get('rooms_off', []))
        server.features_off = set(island.get('features_off', []))
    server.logger.info(f'Island: party from {config.party_start} for {config.party_days} days, '
                       f'{config.client_years_back} years back, rooms off {sorted(server.rooms_off)}, '
                       f'features off {sorted(server.features_off)}')
