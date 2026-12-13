import type { ReactNode } from 'react';
import { cn } from 'src/lib/utils';

/** Centred column of cards, as in the portal layout. */
export function Page({
  title,
  description,
  actions,
  children,
  className,
}: {
  title: ReactNode;
  description?: ReactNode;
  actions?: ReactNode;
  children: ReactNode;
  className?: string;
}) {
  return (
    <div
      className={cn(
        'mx-auto flex w-full max-w-[800px] flex-col gap-8 px-4 py-8 sm:px-6 lg:py-10',
        className,
      )}
    >
      <header className="flex flex-wrap items-end justify-between gap-3 px-1">
        <div className="min-w-0">
          <h1 className="truncate text-2xl font-bold tracking-tight">
            {title}
          </h1>
          {description && (
            <p className="mt-1 text-muted-foreground">{description}</p>
          )}
        </div>
        {actions && <div className="flex items-center gap-2">{actions}</div>}
      </header>
      {children}
    </div>
  );
}

export function SectionCard({
  title,
  action,
  children,
  className,
}: {
  title?: ReactNode;
  action?: ReactNode;
  children: ReactNode;
  className?: string;
}) {
  return (
    <section className={cn('rounded-3xl bg-card p-6 sm:p-7', className)}>
      {(title || action) && (
        <div className="mb-5 flex items-center justify-between gap-3">
          {title && <h2 className="text-lg font-bold">{title}</h2>}
          {action}
        </div>
      )}
      {children}
    </section>
  );
}

/** Settings row: bold title, muted description, control on the right. */
export function SettingRow({
  title,
  description,
  control,
}: {
  title: ReactNode;
  description?: ReactNode;
  control?: ReactNode;
}) {
  return (
    <div className="flex flex-wrap items-center justify-between gap-x-6 gap-y-2 py-2.5">
      <div className="min-w-0 flex-1 basis-64">
        <div className="font-bold">{title}</div>
        {description && (
          <div className="text-muted-foreground">{description}</div>
        )}
      </div>
      {control && <div className="shrink-0">{control}</div>}
    </div>
  );
}

/** A list row on a raised surface: tile, two text lines, trailing actions. */
export function ListRow({
  leading,
  title,
  subtitle,
  trailing,
  className,
}: {
  leading?: ReactNode;
  title: ReactNode;
  subtitle?: ReactNode;
  trailing?: ReactNode;
  className?: string;
}) {
  return (
    <div
      className={cn(
        'flex flex-wrap items-center gap-x-4 gap-y-2 rounded-2xl bg-raised px-4 py-3 animate-in fade-in-0',
        className,
      )}
    >
      {leading}
      <div className="min-w-0 flex-1 basis-48">
        <div className="flex flex-wrap items-center gap-2">{title}</div>
        {subtitle && (
          <div className="break-words text-muted-foreground">{subtitle}</div>
        )}
      </div>
      {trailing && (
        <div className="ml-auto flex shrink-0 items-center gap-2">
          {trailing}
        </div>
      )}
    </div>
  );
}

/** Text-style action, like the portal's bold blue links. */
export function TextAction({
  className,
  tone = 'primary',
  ...props
}: React.ComponentProps<'button'> & { tone?: 'primary' | 'danger' | 'plain' }) {
  return (
    <button
      type="button"
      className={cn(
        'rounded-md px-1 font-bold outline-none transition-opacity hover:opacity-75 focus-visible:ring-[3px] focus-visible:ring-ring disabled:pointer-events-none disabled:opacity-50',
        tone === 'primary' && 'text-primary',
        tone === 'danger' && 'text-destructive',
        tone === 'plain' && 'text-foreground',
        className,
      )}
      {...props}
    />
  );
}
