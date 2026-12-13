import { SquareTerminal } from 'lucide-react';
import type { ReactNode } from 'react';
import { config } from 'src/config';

/** Dark sign-in surface: brand lockup, one centred card, a footer line. */
export function AuthLayout({
  title,
  children,
  footer,
}: {
  title: string;
  children: ReactNode;
  footer?: ReactNode;
}) {
  return (
    <div className="min-h-dvh bg-linear-to-b from-[#080c18] to-[#0c1424] px-4 py-10 text-foreground">
      <div className="flex items-center justify-center gap-2.5 text-[#7d8396]">
        <SquareTerminal className="size-8" strokeWidth={1.75} />
        <span className="text-xl font-bold tracking-tight">
          {config.brand.name}
        </span>
      </div>
      <main className="mx-auto mt-10 w-full max-w-[420px] rounded-3xl border border-[#161e36] bg-linear-to-br from-[#0d1529] to-[#0a1123] px-6 pt-8 pb-7">
        <h1 className="mb-7 text-center text-2xl font-bold">{title}</h1>
        {children}
      </main>
      {footer && (
        <p className="mt-10 text-center text-muted-foreground">{footer}</p>
      )}
    </div>
  );
}

export const authInputClass =
  'h-10 rounded-[10px] border-[#232c44] bg-[#141c30] dark:bg-[#141c30]';
