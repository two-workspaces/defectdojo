"""Railway wrapper: Django's Argon2 hasher, one hash per process at a time.

Each Argon2 hash with Django's settings (which DefectDojo keeps) takes 100 MB of memory
while it runs. Every sign-in attempt runs one, wrong passwords and unknown users too, so
four at once in one uWSGI process (four threads) briefly need 400 MB on top of the app:
on a 0.5 or 1 GB service a handful of simultaneous attempts from anyone got the process
OOM-killed. Here they queue instead; each takes a fraction of a second. Same algorithm and
parameters, so existing password hashes verify unchanged.
"""
import threading

from django.contrib.auth.hashers import Argon2PasswordHasher

_one_at_a_time = threading.Semaphore(1)


class OneAtATimeArgon2PasswordHasher(Argon2PasswordHasher):

    def encode(self, password, salt):
        with _one_at_a_time:
            return super().encode(password, salt)

    def verify(self, password, encoded):
        with _one_at_a_time:
            return super().verify(password, encoded)
