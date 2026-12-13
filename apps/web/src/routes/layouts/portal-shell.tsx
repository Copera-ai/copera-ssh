import { Menu } from 'lucide-react';
import { useEffect, useState } from 'react';
import { Outlet, useLocation } from 'react-router';
import { toast } from 'sonner';
import { Sidebar } from 'src/components/layout/sidebar';
import {
  Sheet,
  SheetContent,
  SheetDescription,
  SheetTitle,
} from 'src/components/ui/sheet';
import { config } from 'src/config';
import { useLiveUpdates } from 'src/hooks/use-live-updates';
import { endSession } from 'src/lib/session';
import { useLogout, useMe } from 'src/queries/auth.queries';
import { useAuthStore } from 'src/stores/auth.store';

/** Light content next to a fixed dark sidebar; a sheet below `md`. */
export function PortalShell() {
  const [menuOpen, setMenuOpen] = useState(false);
  const location = useLocation();
  const logout = useLogout();
  const setUser = useAuthStore((s) => s.setUser);
  const me = useMe();

  // Keep the cached user (sidebar, account page) in step with the server.
  useEffect(() => {
    if (me.data) setUser(me.data);
  }, [me.data, setUser]);

  useLiveUpdates(true);

  // Light theme for the signed-in portal, including portalled dialogs.
  useEffect(() => {
    const root = document.documentElement;
    root.classList.remove('dark');
    root.classList.add('theme-light');
    return () => {
      root.classList.remove('theme-light');
      root.classList.add('dark');
    };
  }, []);

  // biome-ignore lint/correctness/useExhaustiveDependencies: scroll to top on route change
  useEffect(() => {
    document.getElementById('portal-main')?.scrollTo({ top: 0 });
  }, [location.pathname]);

  const signOut = () => {
    // Sign-out deletes this browser's device on the server; drop the local
    // session whatever the outcome.
    logout.mutate(undefined, {
      onSettled: () => {
        endSession();
        toast.success('Signed out');
      },
    });
  };

  return (
    <div className="flex h-dvh overflow-hidden bg-background">
      <aside className="hidden w-[248px] shrink-0 md:block lg:w-[280px]">
        <Sidebar onSignOut={signOut} />
      </aside>

      <Sheet open={menuOpen} onOpenChange={setMenuOpen}>
        <SheetContent
          side="left"
          className="w-[280px] border-none bg-sidebar p-0 text-sidebar-foreground [&>button]:text-sidebar-foreground"
        >
          <SheetTitle className="sr-only">Navigation</SheetTitle>
          <SheetDescription className="sr-only">
            Account, devices, vaults and invitations
          </SheetDescription>
          <Sidebar
            onNavigate={() => setMenuOpen(false)}
            onSignOut={() => {
              setMenuOpen(false);
              signOut();
            }}
          />
        </SheetContent>
      </Sheet>

      <div className="flex min-w-0 flex-1 flex-col">
        <header className="flex h-14 shrink-0 items-center gap-3 bg-sidebar px-4 text-sidebar-foreground md:hidden">
          <button
            type="button"
            aria-label="Open navigation"
            onClick={() => setMenuOpen(true)}
            className="grid size-9 place-items-center rounded-lg hover:bg-sidebar-hover"
          >
            <Menu className="size-5" />
          </button>
          <span className="font-bold">{config.brand.name}</span>
        </header>
        <main id="portal-main" className="min-w-0 flex-1 overflow-y-auto">
          <Outlet />
        </main>
      </div>
    </div>
  );
}
