import type {
  AuthSession,
  Device,
  HealthResponse,
  Invitation,
  InvitationList,
  Member,
  User,
  Vault,
} from '@termio/common';
import { api } from 'src/lib/axios';

import type { Backend } from './backend';

const id = (value: string) => encodeURIComponent(value);

export const httpBackend: Backend = {
  health: async () => (await api.get<HealthResponse>('/health')).data,
  auth: {
    login: async (body) =>
      (await api.post<AuthSession>('/auth/login', body)).data,
    register: async (body) =>
      (await api.post<AuthSession>('/auth/register', body)).data,
    logout: async () => {
      await api.post('/auth/logout');
    },
    changePassword: async (body) => {
      await api.put('/auth/password', body);
    },
    me: async () => (await api.get<User>('/me')).data,
    updateMe: async (body) => (await api.patch<User>('/me', body)).data,
  },
  devices: {
    list: async () => (await api.get<Device[]>('/devices')).data,
    remove: async (deviceId) => {
      await api.delete(`/devices/${id(deviceId)}`);
    },
    signOutAll: async () =>
      (await api.post<{ revoked: number }>('/devices/sign-out-all')).data,
  },
  vaults: {
    list: async () => (await api.get<Vault[]>('/vaults')).data,
    get: async (vaultId) =>
      (await api.get<Vault>(`/vaults/${id(vaultId)}`)).data,
    rename: async (vaultId, body) =>
      (await api.patch<Vault>(`/vaults/${id(vaultId)}`, body)).data,
    members: async (vaultId) =>
      (await api.get<Member[]>(`/vaults/${id(vaultId)}/members`)).data,
    setRole: async (vaultId, userId, role) =>
      (
        await api.patch<Member>(
          `/vaults/${id(vaultId)}/members/${id(userId)}`,
          { role },
        )
      ).data,
    removeMember: async (vaultId, userId) => {
      await api.delete(`/vaults/${id(vaultId)}/members/${id(userId)}`);
    },
    leave: async (vaultId) => {
      await api.delete(`/vaults/${id(vaultId)}/members/me`);
    },
  },
  invites: {
    list: async () => (await api.get<InvitationList>('/invites')).data,
    create: async (vaultId, body) =>
      (await api.post<Invitation>(`/vaults/${id(vaultId)}/invites`, body)).data,
    cancel: async (inviteId) =>
      (await api.post<Invitation>(`/invites/${id(inviteId)}/cancel`)).data,
    decline: async (inviteId) =>
      (await api.post<Invitation>(`/invites/${id(inviteId)}/decline`)).data,
  },
};
