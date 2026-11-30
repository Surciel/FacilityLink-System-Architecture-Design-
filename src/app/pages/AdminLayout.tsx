import { createContext, useCallback, useContext, useEffect, useState } from "react";
import { NavLink, Outlet, useNavigate } from "react-router";
import {
  BarChart3,
  ClipboardList,
  History,
  Inbox,
  LayoutDashboard,
  Loader2,
  LogOut,
  Menu,
  PackageOpen,
  Settings as SettingsIcon,
  X,
} from "lucide-react";
import { toast } from "sonner";
import { supabase } from "../../supabaseClient";
import { api } from "../../lib/api";

// ---------------------------------------------------------------------------
// One admin guard for every admin screen.
//
// The database decides: we ask is_admin() with the signed-in session. Nothing
// about the role is kept in localStorage, so it can't be faked in the
// browser. (Even if someone got past this screen, every admin function checks
// is_admin() again on the server.)
// ---------------------------------------------------------------------------

interface AdminContextValue {
  email: string;
  /** Pending request count shown in the sidebar. Screens call refresh after changes. */
  pendingCount: number;
  refreshPending: () => void;
}

const AdminContext = createContext<AdminContextValue>({
  email: "",
  pendingCount: 0,
  refreshPending: () => {},
});

export const useAdmin = () => useContext(AdminContext);

const MENU = [
  { to: "/admin", icon: LayoutDashboard, label: "Dashboard", end: true },
  { to: "/admin/inbox", icon: Inbox, label: "Inbox", badge: true },
  { to: "/admin/inventory", icon: PackageOpen, label: "Inventory" },
  { to: "/admin/loans", icon: ClipboardList, label: "Lent out" },
  { to: "/admin/past-request", icon: History, label: "Record past request" },
  { to: "/admin/analytics", icon: BarChart3, label: "Analytics Report" },
  { to: "/admin/settings", icon: SettingsIcon, label: "Settings" },
];

export function AdminLayout() {
  const navigate = useNavigate();
  const [state, setState] = useState<"checking" | "ok">("checking");
  const [email, setEmail] = useState("");
  const [pendingCount, setPendingCount] = useState(0);
  const [mobileOpen, setMobileOpen] = useState(false);

  // Guard
  useEffect(() => {
    let cancelled = false;
    (async () => {
      const { data: { session } } = await supabase.auth.getSession();
      if (!session) {
        if (!cancelled) navigate("/admin/login", { replace: true });
        return;
      }
      let ok = false;
      try {
        ok = await api.isAdmin();
      } catch {
        ok = false;
      }
      if (cancelled) return;
      if (!ok) {
        await supabase.auth.signOut();
        toast.error("This account doesn't have admin access.");
        navigate("/admin/login", { replace: true });
        return;
      }
      setEmail(session.user.email ?? "");
      setState("ok");
    })();

    const { data: sub } = supabase.auth.onAuthStateChange((event) => {
      if (event === "SIGNED_OUT") navigate("/admin/login", { replace: true });
    });
    return () => {
      cancelled = true;
      sub.subscription.unsubscribe();
    };
  }, [navigate]);

  const refreshPending = useCallback(() => {
    api
      .listRequests({ status: "pending", limit: 1, offset: 0 })
      .then((r) => setPendingCount(r.total))
      .catch(() => {});
  }, []);

  // Pending badge, kept current by realtime
  useEffect(() => {
    if (state !== "ok") return;
    refreshPending();
    const channel = supabase
      .channel("admin-layout-requests")
      .on("postgres_changes", { event: "*", schema: "public", table: "supply_requests" }, () => refreshPending())
      .subscribe();
    return () => {
      supabase.removeChannel(channel);
    };
  }, [state, refreshPending]);

  const handleLogout = async () => {
    await supabase.auth.signOut();
    toast.success("Signed out");
    navigate("/admin/login", { replace: true });
  };

  if (state === "checking") {
    return (
      <div className="min-h-screen flex items-center justify-center bg-gray-50 text-gray-500 gap-2">
        <Loader2 className="w-5 h-5 animate-spin" /> Checking access…
      </div>
    );
  }

  const nav = (
    <nav className="p-3 space-y-1" aria-label="Admin">
      {MENU.map((item) => {
        const Icon = item.icon;
        return (
          <NavLink
            key={item.to}
            to={item.to}
            end={item.end}
            onClick={() => setMobileOpen(false)}
            className={({ isActive }) =>
              `flex items-center gap-3 px-3 py-2.5 rounded-lg transition-colors text-sm font-medium ${
                isActive ? "bg-[#4A89B0] text-white shadow" : "text-gray-700 hover:bg-gray-100"
              }`
            }
          >
            <Icon className="w-5 h-5 flex-shrink-0" />
            <span className="flex-1">{item.label}</span>
            {item.badge && pendingCount > 0 && (
              <span className="min-w-6 text-center text-xs font-semibold px-1.5 py-0.5 rounded-full bg-amber-100 text-amber-800">
                {pendingCount}
              </span>
            )}
          </NavLink>
        );
      })}
    </nav>
  );

  return (
    <AdminContext.Provider value={{ email, pendingCount, refreshPending }}>
      <div className="min-h-screen bg-gray-50">
        <header className="bg-white shadow-sm fixed top-0 left-0 right-0 z-30">
          <div className="flex items-center justify-between px-4 lg:px-6 h-16">
            <div className="flex items-center gap-3">
              <button
                className="lg:hidden p-2 -ml-2 rounded-lg hover:bg-gray-100"
                onClick={() => setMobileOpen((o) => !o)}
                aria-label="Open menu"
              >
                {mobileOpen ? <X className="w-5 h-5" /> : <Menu className="w-5 h-5" />}
              </button>
              <div className="bg-[#4A89B0] p-2 rounded-lg">
                <PackageOpen className="w-6 h-6 text-white" />
              </div>
              <div>
                <h1 className="font-bold text-gray-900 leading-tight">
                  <span className="hidden sm:inline">FacilityLink: Centralized Inventory System</span>
                  <span className="sm:hidden">FacilityLink</span>
                </h1>
                <p className="text-xs text-gray-500">Admin Portal{email ? ` · ${email}` : ""}</p>
              </div>
            </div>
            <button
              onClick={handleLogout}
              className="flex items-center gap-2 px-3 py-2 text-red-600 hover:bg-red-50 rounded-lg transition-colors"
            >
              <LogOut className="w-5 h-5" />
              <span className="hidden sm:inline">Sign out</span>
            </button>
          </div>
        </header>

        {/* Sidebar: fixed on large screens, a drawer on small ones */}
        <aside className="hidden lg:block fixed top-16 left-0 bottom-0 w-60 bg-white shadow-lg z-20 overflow-y-auto">
          {nav}
        </aside>
        {mobileOpen && (
          <div className="lg:hidden fixed inset-0 top-16 z-20 flex">
            <aside className="w-64 bg-white shadow-xl overflow-y-auto">{nav}</aside>
            <button className="flex-1 bg-black/30" aria-label="Close menu" onClick={() => setMobileOpen(false)} />
          </div>
        )}

        <main className="pt-16 lg:pl-60">
          <div className="p-4 lg:p-8">
            <Outlet />
          </div>
        </main>
      </div>
    </AdminContext.Provider>
  );
}
