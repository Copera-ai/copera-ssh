import { createMutation, createQuery } from 'react-query-kit';
import { queryKeys } from 'src/lib/query-keys';
import { DevicesService } from 'src/services/devices.service';

export const useDevices = createQuery({
  queryKey: queryKeys.devices,
  fetcher: () => DevicesService.list(),
});

export const useRemoveDevice = createMutation({
  mutationFn: DevicesService.remove,
});
export const useSignOutAll = createMutation({
  mutationFn: DevicesService.signOutAll,
});
