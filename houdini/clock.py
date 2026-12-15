"""The date clients are told. Party content unlocks by it, and the media is a
past year's, so it can run some years behind; nothing else on the server does."""
import time
from datetime import datetime

import pytz


def client_now(config):
    now = datetime.fromtimestamp(int(time.time()), pytz.timezone(config.timezone))
    years_back = config.client_years_back
    if not years_back:
        return now
    try:
        return now.replace(year=now.year - years_back)
    except ValueError:  # 29 February of a year that had none
        return now.replace(year=now.year - years_back, day=28)
