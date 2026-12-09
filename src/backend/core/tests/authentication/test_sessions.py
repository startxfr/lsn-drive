"""Tests for the session store."""

import asyncio
from unittest import mock

from django.contrib.sessions.backends.cache import KEY_PREFIX
from django.contrib.sessions.models import Session
from django.core.cache import cache

import pytest
from redis.exceptions import TimeoutError as RedisTimeoutError
from rest_framework.test import APIClient

from core import factories
from core.authentication.sessions import SessionStore

pytestmark = pytest.mark.django_db


def test_sessions_cache_error_keeps_session():
    """A session the cache fails to read should raise instead of logging the user out."""
    user = factories.UserFactory()
    client = APIClient()
    client.force_login(user)
    cache_get = cache.get

    def get(key, *args, **kwargs):
        if key.startswith(KEY_PREFIX):
            raise RedisTimeoutError("Timeout reading from socket")
        return cache_get(key, *args, **kwargs)

    with mock.patch.object(cache, "get", side_effect=get):
        with pytest.raises(RedisTimeoutError):
            client.get("/api/v1.0/users/me/")

    response = client.get("/api/v1.0/users/me/")
    assert response.status_code == 200
    assert response.json()["id"] == str(user.id)


def test_sessions_cache_error_raises_async():
    """A session the cache fails to read asynchronously should raise instead of resetting."""
    store = SessionStore(session_key="abcdefghijklmnop")
    load = store.aload()

    with (
        mock.patch.object(
            cache, "aget", side_effect=RedisTimeoutError("Timeout reading from socket")
        ),
        pytest.raises(RedisTimeoutError),
    ):
        asyncio.run(load)

    assert store.session_key == "abcdefghijklmnop"


CACHED_DB_ENGINE = "django.contrib.sessions.backends.cached_db"


def test_sessions_engine_is_the_drive_store_by_default(settings):
    """Without a SESSION_ENGINE setting the sessions stay in the cache, in the Drive store."""
    assert settings.SESSION_ENGINE == "core.authentication.sessions"


def test_sessions_engine_cached_db_logs_in_and_writes_the_database(settings):
    """With SESSION_ENGINE set to cached_db a login writes a database session that the API accepts."""
    settings.SESSION_ENGINE = CACHED_DB_ENGINE
    user = factories.UserFactory()
    client = APIClient()
    client.force_login(user)

    assert Session.objects.count() == 1

    response = client.get("/api/v1.0/users/me/")
    assert response.status_code == 200
    assert response.json()["id"] == str(user.id)


def test_sessions_engine_cached_db_cache_error_keeps_session(settings):
    """With cached_db, a session the cache fails to read is read from the database, not reset."""
    settings.SESSION_ENGINE = CACHED_DB_ENGINE
    user = factories.UserFactory()
    client = APIClient()
    client.force_login(user)
    cache_get = cache.get

    def get(key, *args, **kwargs):
        if key.startswith(KEY_PREFIX):
            raise RedisTimeoutError("Timeout reading from socket")
        return cache_get(key, *args, **kwargs)

    with mock.patch.object(cache, "get", side_effect=get):
        response = client.get("/api/v1.0/users/me/")

    assert response.status_code == 200
    assert response.json()["id"] == str(user.id)
    assert Session.objects.count() == 1


def test_sessions_engine_cached_db_deleted_session_logs_out(settings):
    """With cached_db, deleting the database session (back-channel logout) ends the login."""
    settings.SESSION_ENGINE = CACHED_DB_ENGINE
    user = factories.UserFactory()
    client = APIClient()
    client.force_login(user)
    assert client.get("/api/v1.0/users/me/").status_code == 200

    Session.objects.all().delete()
    cache.clear()

    assert client.get("/api/v1.0/users/me/").status_code == 401
