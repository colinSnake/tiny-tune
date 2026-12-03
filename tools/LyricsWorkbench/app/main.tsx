import { createRoot } from 'react-dom/client';
import Workbench from './workbench';
import { ToastProvider } from './toast';
import './styles.css';
import './workbench.css';
import './toast.css';

const root = document.getElementById('root');
if (!root) throw new Error('页面根节点不存在。');
createRoot(root).render(<ToastProvider><Workbench /></ToastProvider>);
