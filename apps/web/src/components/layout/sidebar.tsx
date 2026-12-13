import {
  Download,
  ExternalLink,
  KeyRound,
  LogOut,
  type LucideIcon,
  Mail,
  MonitorSmartphone,
  UserRound,
} from 'lucide-react';
import { NavLink } from 'react-router';
import { Avatar } from 'src/components/common/visuals';
import { config } from 'src/config';
import { isOpenInvitation } from 'src/lib/invitations';
import { macDownloadUrl } from 'src/lib/links';
import { cn } from 'src/lib/utils';
import { useInvites } from 'src/queries/invites.queries';
import { useAuthStore } from 'src/stores/auth.store';

const NAV: { to: string; label: string; icon: LucideIcon; end?: boolean }[] = [
  { to: '/', label: 'Account', icon: UserRound, end: true },
  { to: '/devices', label: 'Devices', icon: MonitorSmartphone },
  { to: '/vaults', label: 'Vaults', icon: KeyRound },
  { to: '/invitations', label: 'Invitations', icon: Mail },
];

const itemClass =
  'flex h-10 w-full items-center gap-3.5 rounded-[10px] px-3.5 text-[15px] text-sidebar-foreground outline-none transition-colors hover:bg-sidebar-hover focus-visible:ring-2 focus-visible:ring-primary';

export function Sidebar({
  onNavigate,
  onSignOut,
}: {
  onNavigate?: () => void;
  onSignOut: () => void;
}) {
  const user = useAuthStore((s) => s.user);
  const invites = useInvites();
  const incomingOpen =
    invites.data?.incoming.filter(isOpenInvitation).length ?? 0;

  return (
    <nav
      aria-label="Main"
      className="flex h-full flex-col bg-sidebar px-5 pt-8 pb-6 text-sidebar-foreground"
    >
      <div className="mb-8 flex items-center gap-3 px-2">
        <Avatar name={user?.name ?? ''} />
        <div className="min-w-0">
          <div className="truncate text-xl leading-tight font-bold">
            {config.brand.name}
          </div>
          <div className="truncate text-[13px] text-sidebar-foreground/85">
            {user?.name}
          </div>
        </div>
      </div>

      <ul className="flex flex-col gap-1.5">
        {NAV.map(({ to, label, icon: Icon, end }) => (
          <li key={to}>
            <NavLink
              to={to}
              end={end}
              onClick={onNavigate}
              className={({ isActive }) =>
                cn(itemClass, isActive && 'bg-sidebar-selected')
              }
            >
              <Icon className="size-5" strokeWidth={2} />
              <span className="flex-1">{label}</span>
              {label === 'Invitations' && incomingOpen > 0 && (
                <span
                  className="grid h-5 min-w-5 place-items-center rounded-full bg-primary px-1.5 text-[11px] font-bold text-white"
                  title={`${incomingOpen} invitation(s) waiting for you`}
                >
                  {incomingOpen}
                </span>
              )}
            </NavLink>
          </li>
        ))}
      </ul>

      <div className="my-5 h-px bg-sidebar-border" />

      <ul className="flex flex-col gap-1.5">
        <li>
          <a
            href={macDownloadUrl}
            target="_blank"
            rel="noreferrer"
            className={itemClass}
          >
            <Download className="size-5" strokeWidth={2} />
            <span className="flex-1">Get the Mac app</span>
            <ExternalLink className="size-3.5 text-sidebar-muted" />
          </a>
        </li>
        <li>
          <button type="button" onClick={onSignOut} className={itemClass}>
            <LogOut className="size-5" strokeWidth={2} />
            <span>Sign out</span>
          </button>
        </li>
      </ul>

      <p className="mt-auto px-2 pt-6 text-xs text-sidebar-muted">
        End-to-end encrypted. Vault contents open only in the Mac app.
        <br />v{config.version}
      </p>
    </nav>
  );
}
