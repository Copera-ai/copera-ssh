import { AlertTriangle, type LucideIcon } from 'lucide-react';
import type { ReactNode } from 'react';
import { Button } from 'src/components/ui/button';
import { errorMessage } from 'src/lib/api-error';
import { cn } from 'src/lib/utils';

import { Spinner } from './visuals';

export function LoadingState({ className }: { className?: string }) {
  return (
    <div className={cn('grid place-items-center py-12', className)}>
      <Spinner />
    </div>
  );
}

export function ErrorState({
  error,
  onRetry,
  className,
}: {
  error: unknown;
  onRetry?: () => void;
  className?: string;
}) {
  return (
    <div
      role="alert"
      className={cn(
        'flex flex-col items-center gap-3 py-10 text-center',
        className,
      )}
    >
      <AlertTriangle className="size-6 text-destructive" />
      <p className="max-w-sm text-muted-foreground">{errorMessage(error)}</p>
      {onRetry && (
        <Button variant="outline" size="sm" onClick={onRetry}>
          Try again
        </Button>
      )}
    </div>
  );
}

export function EmptyState({
  icon: Icon,
  title,
  description,
  action,
  className,
}: {
  icon: LucideIcon;
  title: ReactNode;
  description?: ReactNode;
  action?: ReactNode;
  className?: string;
}) {
  return (
    <div
      className={cn(
        'flex flex-col items-center gap-2 rounded-2xl bg-raised px-6 py-10 text-center',
        className,
      )}
    >
      <Icon className="mb-1 size-7 text-muted-foreground" strokeWidth={1.5} />
      <p className="font-bold">{title}</p>
      {description && (
        <p className="max-w-md text-muted-foreground">{description}</p>
      )}
      {action && <div className="mt-2">{action}</div>}
    </div>
  );
}

/**
 * One place for the loading / error / empty / data switch of a query.
 */
export function QueryView<T>({
  query,
  isEmpty,
  empty,
  children,
}: {
  query: {
    data: T | undefined;
    error: unknown;
    isPending: boolean;
    refetch: () => unknown;
  };
  isEmpty?: (data: T) => boolean;
  empty?: ReactNode;
  children: (data: T) => ReactNode;
}) {
  if (query.isPending) return <LoadingState />;
  if (query.data === undefined) {
    return <ErrorState error={query.error} onRetry={() => query.refetch()} />;
  }
  if (isEmpty?.(query.data) && empty) return empty;
  return children(query.data);
}
