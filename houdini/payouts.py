"""Coins the multiplayer games pay; --payouts points at a JSON file overriding them."""
import json

# Club Penguin's original payouts, used when no file is given.
DEFAULTS = {
    'mancala': {'win': 10, 'lose': 5, 'tie': 5},
    'four': {'win': 10, 'lose': 5, 'tie': 5},
    'sled': {'places': [20, 10, 5, 5]},
    'treasurehunt': {'multiplier': 1},
}


def load(path):
    payouts = {game: dict(values) for game, values in DEFAULTS.items()}
    if path:
        with open(path) as file:
            for game, values in json.load(file).items():
                payouts.setdefault(game, {}).update(values)
    return payouts
