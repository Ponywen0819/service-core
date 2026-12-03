import { AppShell, useDocumentTitle } from '@ponywen0819/ui-kit'
import { SERVICES } from './services'

export function App() {
  useDocumentTitle('服務入口｜ponygames')
  return (
    <AppShell brand="ponygames">
      <h1>服務入口</h1>
      <p className="ui-muted">所有服務都要先通過 Cloudflare Access 登入。</p>
      <ul className="ui-rows portal-services">
        {SERVICES.map((s) => (
          <li key={s.host}>
            <a href={`https://${s.host}/`}>
              <span className="ui-rows-key">{s.name}</span>
              <span className="ui-rows-text">
                {s.description}
                <span className="portal-host">{s.host}</span>
              </span>
            </a>
          </li>
        ))}
      </ul>
    </AppShell>
  )
}
