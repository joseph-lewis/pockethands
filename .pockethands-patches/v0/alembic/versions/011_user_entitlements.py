"""user_entitlements table (PRD §9.1)

Revision ID: 011_user_entitlements
Revises: 010_mcp_community_submissions
Create Date: 2026-05-26

Idempotent — guarded with `CREATE TABLE IF NOT EXISTS` via the SQLite
dialect, so re-running on a deploy that already provisioned the table
(e.g. via `Base.metadata.create_all`) is a no-op.
"""
from __future__ import annotations

import sqlalchemy as sa
from alembic import op

# Revision identifiers, used by Alembic.
revision = '011_user_entitlements'
down_revision = '010_mcp_community_submissions'
branch_labels = None
depends_on = None


def upgrade() -> None:
    bind = op.get_bind()
    inspector = sa.inspect(bind)
    if 'user_entitlements' in inspector.get_table_names():
        # Already provisioned (e.g. tests use Base.metadata.create_all to
        # build a tmp DB; the migration is then a no-op).
        return
    op.create_table(
        'user_entitlements',
        sa.Column('user_safe_id', sa.String(), nullable=False),
        sa.Column('entitlement', sa.String(), nullable=False),
        sa.Column('granted_at', sa.DateTime(timezone=True), nullable=False),
        sa.Column('expires_at', sa.DateTime(timezone=True), nullable=True),
        sa.Column('source', sa.String(), nullable=False),
        sa.Column('stripe_subscription_id', sa.String(), nullable=True),
        sa.Column('stripe_customer_id', sa.String(), nullable=True),
        sa.Column('last_updated_at', sa.DateTime(timezone=True), nullable=False),
        sa.PrimaryKeyConstraint(
            'user_safe_id', 'entitlement', name='pk_user_entitlements',
        ),
    )
    op.create_index(
        'ix_user_entitlements_user_safe_id',
        'user_entitlements',
        ['user_safe_id'],
        unique=False,
    )


def downgrade() -> None:
    op.drop_index(
        'ix_user_entitlements_user_safe_id',
        table_name='user_entitlements',
    )
    op.drop_table('user_entitlements')
