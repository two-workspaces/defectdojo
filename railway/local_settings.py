# Railway wrapper: loaded last by dojo/settings/settings.py (upstream's optional
# local_settings.py hook), after settings.dist.py has read every DD_ variable.

# TCP keepalives on the Postgres connection. When Postgres is redeployed, the old
# connection of a long-running process (the Celery worker) dies without a reset; with
# keepalives it notices within about a minute instead of hanging on a dead socket.
_db = DATABASES["default"]  # noqa: F821 - defined by settings.dist.py
if "postgresql" in _db.get("ENGINE", ""):
    _db.setdefault("OPTIONS", {}).update({
        "connect_timeout": 10,
        "keepalives": 1,
        "keepalives_idle": 30,
        "keepalives_interval": 10,
        "keepalives_count": 3,
    })

# Argon2 (100 MB per hash) one at a time per process instead of one per thread: see
# dojo/railway_hashers.py. Same algorithm and parameters, so stored hashes still verify.
PASSWORD_HASHERS = [  # noqa: F821 - PASSWORD_HASHERS is defined by settings.dist.py
    "dojo.railway_hashers.OneAtATimeArgon2PasswordHasher",
    *(h for h in PASSWORD_HASHERS if h != "django.contrib.auth.hashers.Argon2PasswordHasher"),  # noqa: F821
]
