import type {
  AuthSession,
  ChangePasswordRequest,
  CreateInvitationRequest,
  Device,
  HealthResponse,
  Invitation,
  InvitationList,
  LoginRequest,
  Member,
  MemberRole,
  RegisterRequest,
  UpdateMeRequest,
  UpdateVaultRequest,
  User,
  Vault,
} from '@termio/common';

/**
 * Everything the portal asks of the API. Only key-free routes: the portal
 * never calls a ✱ route, nor invitation accept/respond/reveal, member grant
 * or pin, pairing or key routes (docs/plan.md §4.4, docs/E2E.md §7).
 */
export interface Backend {
  /** Public: version and whether sign-up is open. */
  health(): Promise<HealthResponse>;
  auth: {
    login(body: LoginRequest): Promise<AuthSession>;
    register(body: RegisterRequest): Promise<AuthSession>;
    logout(): Promise<void>;
    changePassword(body: ChangePasswordRequest): Promise<void>;
    me(): Promise<User>;
    updateMe(body: UpdateMeRequest): Promise<User>;
  };
  devices: {
    list(): Promise<Device[]>;
    remove(id: string): Promise<void>;
    signOutAll(): Promise<{ revoked: number }>;
  };
  vaults: {
    list(): Promise<Vault[]>;
    get(id: string): Promise<Vault>;
    rename(id: string, body: UpdateVaultRequest): Promise<Vault>;
    members(id: string): Promise<Member[]>;
    setRole(id: string, userId: string, role: MemberRole): Promise<Member>;
    removeMember(id: string, userId: string): Promise<void>;
    leave(id: string): Promise<void>;
  };
  invites: {
    list(): Promise<InvitationList>;
    create(vaultId: string, body: CreateInvitationRequest): Promise<Invitation>;
    cancel(id: string): Promise<Invitation>;
    decline(id: string): Promise<Invitation>;
  };
}

let backend: Promise<Backend> | undefined;

export function getBackend(): Promise<Backend> {
  backend ??= import('./http.backend').then((m) => m.httpBackend);
  return backend;
}
