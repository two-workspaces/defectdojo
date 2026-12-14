"""Checks the Railway wrapper runs before DefectDojo starts, without loading Django
(that takes seconds and fails with a traceback instead of a reason).

  check.py vars   -> exit 0, or exit 2 printing "TITLE\\nBODY" for the notice page
  check.py db     -> exit 0 printing "users=N admin=0|1 existing=NAME", or exit 1/2
                     printing "TITLE\\nBODY" (1 = may fix itself, keep retrying)
  check.py redis  -> exit 0, or exit 1/2 printing "TITLE\\nBODY"
"""
import os
import re
import sys
from urllib.parse import urlsplit

# Public values from upstream's docker-compose.yml and settings.dist.py: anyone can read them.
SHIPPED = {"hhZCp@D28z!n@NED*yB!ROMt+WzsY*iq", "&91a*agLqesc*0DJ+2*bAbsUZfR*4nLw", "."}


def fail(code, title, body):
    print(title)
    print(body)
    sys.exit(code)


def check_vars():
    role = os.environ.get("DD_ROLE", "web")
    if role not in ("web", "worker"):
        fail(2, "DD_ROLE is not web or worker",
             f"DD_ROLE is '{role}'. The DefectDojo service needs DD_ROLE=web, the Worker service DD_ROLE=worker.")
    for name, minimum in (("DD_SECRET_KEY", 32), ("DD_CREDENTIAL_AES_256_KEY", 32)):
        value = os.environ.get(name, "")
        if value in SHIPPED:
            fail(2, f"{name} is a public default",
                 f"{name} is empty or the value shipped with DefectDojo, which anyone can read.\n"
                 f"Set it to a random value of {minimum} or more characters (the template generates one), then redeploy.")
        if len(value) < minimum:
            fail(2, f"{name} is too short",
                 f"{name} has {len(value)} characters; it needs at least {minimum}.\n"
                 "Restore the generated value or set a longer random one, then redeploy. "
                 + ("Changing DD_SECRET_KEY signs everyone out." if name == "DD_SECRET_KEY" else
                    "Changing DD_CREDENTIAL_AES_256_KEY on a running instance makes saved tool and Jira passwords unreadable."))
    url = os.environ.get("DD_DATABASE_URL", "")
    u = urlsplit(url)
    if u.scheme not in ("postgres", "postgresql", "pgsql") or not u.hostname or not u.path.strip("/"):
        fail(2, "DD_DATABASE_URL is not a Postgres address",
             "DD_DATABASE_URL must look like postgresql://user:password@host:5432/database "
             "(the template sets it to ${{Postgres.DATABASE_URL}}).")
    broker = os.environ.get("DD_CELERY_BROKER_URL", "")
    b = urlsplit(broker)
    if b.scheme not in ("redis", "rediss") or not b.hostname:
        fail(2, "DD_CELERY_BROKER_URL is not a Redis address",
             "DD_CELERY_BROKER_URL must look like redis://default:password@host:6379/0 "
             "(the template builds it from the Redis service's REDIS_URL).")
    if role == "web":
        site = os.environ.get("DD_SITE_URL", "")
        s = urlsplit(site)
        if s.scheme not in ("http", "https") or not s.hostname:
            fail(2, "DD_SITE_URL is not a web address",
                 f"DD_SITE_URL is '{site}'. Set it to the address people open, e.g. https://your-domain "
                 "(the template sets https://${{RAILWAY_PUBLIC_DOMAIN}}: generate a domain for this service if it has none).")


def check_db():
    import psycopg
    try:
        conn = psycopg.connect(os.environ["DD_DATABASE_URL"], connect_timeout=10)
    except psycopg.OperationalError as e:
        msg = str(e).strip().splitlines()[-1] if str(e).strip() else type(e).__name__
        if "password authentication failed" in msg or "role" in msg and "does not exist" in msg:
            fail(1, "Postgres refused the password",
                 f"Postgres said: {msg}\nDD_DATABASE_URL should be ${{{{Postgres.DATABASE_URL}}}}. "
                 "Retrying every 15 seconds.")
        if "database" in msg and "does not exist" in msg:
            fail(1, "the database does not exist",
                 f"Postgres said: {msg}\nCheck the database name in DD_DATABASE_URL. Retrying every 15 seconds.")
        fail(1, "waiting for Postgres",
             f"Postgres doesn't answer yet: {msg}\nThis page goes away by itself once it does.")
    with conn:
        cur = conn.cursor()
        cur.execute("select to_regclass('public.auth_user') is not null")
        if not cur.fetchone()[0]:
            print("users=0 admin=0 existing=")
            return
        cur.execute("select count(*) from auth_user")
        users = cur.fetchone()[0]
        cur.execute("select 1 from auth_user where username = %s", (os.environ.get("DD_ADMIN_USER", ""),))
        admin = 1 if cur.fetchone() else 0
        # an account that already exists, superusers first (stands in for a renamed DD_ADMIN_USER)
        cur.execute("select username from auth_user order by is_superuser desc, id limit 1")
        row = cur.fetchone()
        print(f"users={users} admin={admin} existing={row[0] if row else ''}")


def check_redis():
    import redis
    try:
        r = redis.Redis.from_url(os.environ["DD_CELERY_BROKER_URL"], socket_connect_timeout=10, socket_timeout=10)
        r.ping()
    except redis.AuthenticationError as e:
        fail(1, "Redis refused the password",
             f"Redis said: {e}\nDD_CELERY_BROKER_URL and DD_CACHE_URL are built from ${{{{Redis.REDIS_URL}}}}. "
             "Retrying every 15 seconds.")
    except Exception as e:  # noqa: BLE001 - any failure means "not reachable yet"
        fail(1, "waiting for Redis",
             f"Redis doesn't answer yet: {e}\nThis page goes away by itself once it does.")


def check_admin_vars():
    """Only on a database without accounts: the first admin must be claimable by nobody else."""
    name = os.environ.get("DD_ADMIN_USER", "")
    password = os.environ.get("DD_ADMIN_PASSWORD", "")
    mail = os.environ.get("DD_ADMIN_MAIL", "")
    if not re.fullmatch(r"[\w.@+-]{1,150}", name):
        fail(2, "DD_ADMIN_USER is not a valid user name",
             f"DD_ADMIN_USER is '{name}'. Use letters, digits and @ . + - _ (for example admin), then redeploy. "
             "Nothing was created.")
    if len(password) < 12:
        fail(2, "the admin password is too short",
             f"DD_ADMIN_PASSWORD has {len(password)} characters; the first admin account needs at least 12.\n"
             "Nothing was created. Restore the generated password or set a longer one, then redeploy.")
    if not re.fullmatch(r"[^@\s]+@[^@\s]+", mail):
        fail(2, "DD_ADMIN_MAIL is not an email address",
             f"DD_ADMIN_MAIL is '{mail}'. Set an address like you@example.com, then redeploy. Nothing was created.")


if __name__ == "__main__":
    {"vars": check_vars, "db": check_db, "redis": check_redis, "admin": check_admin_vars}[sys.argv[1]]()
