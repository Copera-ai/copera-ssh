import { createMutation, createQuery } from 'react-query-kit';
import { queryKeys } from 'src/lib/query-keys';
import { AuthService } from 'src/services/auth.service';

export const useHealth = createQuery({
  queryKey: queryKeys.health,
  fetcher: () => AuthService.health(),
  staleTime: 5 * 60_000,
});

export const useMe = createQuery({
  queryKey: queryKeys.me,
  fetcher: () => AuthService.me(),
});

export const useLogin = createMutation({ mutationFn: AuthService.login });
export const useRegister = createMutation({ mutationFn: AuthService.register });
export const useLogout = createMutation({ mutationFn: AuthService.logout });
export const useUpdateMe = createMutation({ mutationFn: AuthService.updateMe });
export const useChangePassword = createMutation({
  mutationFn: AuthService.changePassword,
});
