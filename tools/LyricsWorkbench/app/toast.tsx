import { CircleCheck, Info, CircleX, TriangleAlert, X } from 'lucide-react';
import { createContext, useCallback, useContext, useEffect, useRef, useState, type ReactNode } from 'react';
import { createPortal } from 'react-dom';

const variants = {
  success: { label: '成功', Icon: CircleCheck },
  info: { label: '提示', Icon: Info },
  warning: { label: '警告', Icon: TriangleAlert },
  error: { label: '失败', Icon: CircleX },
};

export type ToastMessage = {
  kind: keyof typeof variants;
  message: string;
  retry?: { run: () => void; at?: number };
};

const toastDuration = 5000;
const exitDuration = 180;

type Toast = ToastMessage & { id: number };
const ToastContext = createContext<(message: ToastMessage) => void>(() => undefined);
export const useToast = () => useContext(ToastContext);

function ToastCard({ toast, onDismiss }: { toast: Toast; onDismiss: (id: number) => void }) {
  const { id, kind, message, retry } = toast;
  const { label, Icon } = variants[kind];
  const [exiting, setExiting] = useState(false);
  const [now, setNow] = useState(Date.now);
  const retryAt = retry?.at ?? 0;
  const wait = Math.max(0, Math.ceil((retryAt - now) / 1000));

  useEffect(() => {
    if (!wait) return;
    const timer = window.setTimeout(() => setNow(Date.now()), Math.min(1000, retryAt - now));
    return () => window.clearTimeout(timer);
  }, [now, retryAt, wait]);

  useEffect(() => {
    // Include the exit animation in the five-second lifetime for every state.
    const timer = window.setTimeout(() => setExiting(true), toastDuration - exitDuration);
    return () => window.clearTimeout(timer);
  }, []);

  useEffect(() => {
    if (!exiting) return;
    // The fallback also removes the toast when reduced motion disables animation.
    const timer = window.setTimeout(() => onDismiss(id), exitDuration);
    return () => window.clearTimeout(timer);
  }, [exiting, id, onDismiss]);

  return <div className="wb-toast" data-kind={kind} data-exiting={exiting || undefined}>
    <Icon className="wb-toast-icon" size={19} aria-hidden="true" />
    <div className="wb-toast-body">
      <p role={kind === 'error' ? 'alert' : 'status'}><span className="sr-only">{label}：</span>{message}</p>
      {retry && <button type="button" className="wb-toast-retry"
        onClick={() => { setExiting(true); retry.run(); }} disabled={exiting || wait > 0}>{wait ? `${wait} 秒后重试` : '重试'}</button>}
    </div>
    <button type="button" className="wb-toast-close" aria-label="关闭提示" disabled={exiting} onClick={() => setExiting(true)}><X size={16} aria-hidden="true" /></button>
  </div>;
}

export function ToastProvider({ children }: { children: ReactNode }) {
  const [toasts, setToasts] = useState<Toast[]>([]);
  const sequence = useRef(0);
  const notify = useCallback((message: ToastMessage) => {
    const toast = { ...message, id: ++sequence.current };
    setToasts(current => {
      const distinct = current.filter(item => item.kind !== toast.kind || item.message !== toast.message);
      return [...distinct.slice(-4), toast];
    });
  }, []);
  const dismiss = useCallback((id: number) => setToasts(current => current.filter(toast => toast.id !== id)), []);

  return <ToastContext.Provider value={notify}>
    {children}
    {!!toasts.length && createPortal(<aside className="wb-toast-stack" aria-label="操作提示">
      {toasts.map(toast => <ToastCard key={toast.id} toast={toast} onDismiss={dismiss} />)}
    </aside>, document.body)}
  </ToastContext.Provider>;
}
