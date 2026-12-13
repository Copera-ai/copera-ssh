import { QueryClient } from '@tanstack/react-query';

import { statusOf } from './api-error';

export const queryClient = new QueryClient({
  defaultOptions: {
    queries: {
      // 4xx answers are final (the axios layer already refreshed on 401).
      retry: (count, error) => {
        const status = statusOf(error);
        return count < 1 && (status === undefined || status >= 500);
      },
      refetchOnWindowFocus: true,
      staleTime: 15_000,
    },
  },
});
