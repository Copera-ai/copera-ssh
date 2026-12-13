import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import { App } from 'src/app';
import { setSignedOutHandler } from 'src/lib/axios';
import { endSession } from 'src/lib/session';
import { syncAuthAcrossTabs } from 'src/stores/auth.store';
import 'src/app.css';

// A refresh that fails with 401 means the session is gone: back to /login.
setSignedOutHandler(endSession);
syncAuthAcrossTabs();

const root = document.getElementById('root');
if (!root) throw new Error('Root element #root not found');

createRoot(root).render(
  <StrictMode>
    <App />
  </StrictMode>,
);
