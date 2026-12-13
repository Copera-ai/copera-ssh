import type {
  ChangePasswordRequest,
  LoginRequest,
  RegisterRequest,
  UpdateMeRequest,
} from '@termio/common';

import { getBackend } from './backend';

export const health = async () => (await getBackend()).health();
export const login = async (body: LoginRequest) =>
  (await getBackend()).auth.login(body);
export const register = async (body: RegisterRequest) =>
  (await getBackend()).auth.register(body);
export const logout = async () => (await getBackend()).auth.logout();
export const changePassword = async (body: ChangePasswordRequest) =>
  (await getBackend()).auth.changePassword(body);
export const me = async () => (await getBackend()).auth.me();
export const updateMe = async (body: UpdateMeRequest) =>
  (await getBackend()).auth.updateMe(body);

export * as AuthService from './auth.service';
