"""Add user_id columns to per-user isolation tables (PocketHands T-B2).

Revision ID: 010
Revises: 009
Create Date: 2026-05-19 13:55:00.000000

PocketHands T-B2 patch:
- conversation_metadata: add created_by_user_id (nullable, indexed).
- event_callback: add user_id (nullable, indexed).
- event_callback_result: add user_id (nullable, indexed).
- pending_messages: add user_id (nullable, indexed).
- Backfill all pre-existing rows to 'github:42229769' (joseph-lewis, the sole real
  user per AUDIT_SQL_ISOLATION.md). After backfill, future inserts populate the
  column directly via SQLEventCallbackService/SQLPendingMessageService/etc.

Idempotent: SQLAlchemy Base.metadata.create_all(...) in app_lifespan runs
BEFORE `alembic upgrade head` and may already have materialised these columns
from the patched stored models. Every add_column/create_index/drop_column/
drop_index is guarded by an inspector check, and the backfill keeps its
WHERE ... IS NULL guard so a re-run is a no-op.

Companion to the overlay services in:
- app_server/app_conversation/sql_app_conversation_info_service.py
- app_server/event_callback/sql_event_callback_service.py
- app_server/pending_messages/pending_message_service.py
"""

from typing import Sequence, Union

import sqlalchemy as sa
from alembic import op

revision: str = '010'
down_revision: Union[str, None] = '009'
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


# Sole real user prior to this migration (per AUDIT_SQL_ISOLATION.md).
_BACKFILL_USER_ID = 'github:42229769'


# (table, column, index_name) tuples — applied in order for upgrade,
# reversed for downgrade. Keep these in sync with the patched stored models.
_USER_ID_COLUMNS = (
    ('conversation_metadata', 'created_by_user_id',
     'ix_conversation_metadata_created_by_user_id'),
    ('event_callback', 'user_id', 'ix_event_callback_user_id'),
    ('event_callback_result', 'user_id', 'ix_event_callback_result_user_id'),
    ('pending_messages', 'user_id', 'ix_pending_messages_user_id'),
)


def upgrade() -> None:
    """Add user_id columns + indices (idempotent), then backfill existing rows."""

    bind = op.get_bind()
    inspector = sa.inspect(bind)

    for table, col, idx in _USER_ID_COLUMNS:
        existing_cols = {c['name'] for c in inspector.get_columns(table)}
        if col not in existing_cols:
            op.add_column(
                table,
                sa.Column(col, sa.String(), nullable=True),
            )
        existing_idxs = {i['name'] for i in inspector.get_indexes(table)}
        if idx not in existing_idxs:
            op.create_index(
                op.f(idx),
                table,
                [col],
                unique=False,
            )

    # Backfill pre-existing rows to the sole real pre-migration user.
    # WHERE ... IS NULL keeps this safe to re-run.
    for table, col, _idx in _USER_ID_COLUMNS:
        bind.execute(
            sa.text(
                f'UPDATE {table} SET {col} = :user_id WHERE {col} IS NULL'
            ),
            {'user_id': _BACKFILL_USER_ID},
        )


def downgrade() -> None:
    """Drop the indices and columns (idempotent reverse of upgrade)."""

    bind = op.get_bind()
    inspector = sa.inspect(bind)

    for table, col, idx in reversed(_USER_ID_COLUMNS):
        existing_idxs = {i['name'] for i in inspector.get_indexes(table)}
        if idx in existing_idxs:
            op.drop_index(op.f(idx), table_name=table)
        existing_cols = {c['name'] for c in inspector.get_columns(table)}
        if col in existing_cols:
            op.drop_column(table, col)
