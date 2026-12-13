import type { VaultRole } from '@termio/common';

export const ROLE_LABELS: Record<VaultRole, string> = {
  owner: 'Owner',
  editor: 'Editor',
  viewer: 'Viewer',
};

export const ROLE_HINTS: Record<VaultRole, string> = {
  owner: 'Manages members and the vault key',
  editor: 'Can view and change items',
  viewer: 'Can only view items',
};
