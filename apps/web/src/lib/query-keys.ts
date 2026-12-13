export const queryKeys = {
  health: ['health'] as const,
  me: ['me'] as const,
  devices: ['devices'] as const,
  vaults: {
    all: ['vaults'] as const,
    list: ['vaults', 'list'] as const,
    detail: ['vaults', 'detail'] as const,
    members: ['vaults', 'members'] as const,
  },
  invites: ['invites'] as const,
} as const;
