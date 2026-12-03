import React, { useState } from 'react';
import { loadConfig, saveConfig } from './config.js';
import Sidebar from './components/Sidebar.jsx';
import SettingsModal from './components/SettingsModal.jsx';
import PromptTemplate from './features/PromptTemplate.jsx';
import PromptDecorator from './features/PromptDecorator.jsx';
import RateLimiting from './features/RateLimiting.jsx';
import SemanticCaching from './features/SemanticCaching.jsx';
import ContentLength from './features/ContentLength.jsx';
import SemanticPromptGuardrail from './features/SemanticPromptGuardrail.jsx';
import UrlGuardrail from './features/UrlGuardrail.jsx';
import PiiMasking from './features/PiiMasking.jsx';
import SpendLimit from './features/SpendLimit.jsx';
import PromptCompression from './features/PromptCompression.jsx';
import PromptInjection from './features/PromptInjection.jsx';
import AzureContentSafety from './features/AzureContentSafety.jsx';
import ModelRollout from './features/ModelRollout.jsx';
// import TimeRouting from './features/TimeRouting.jsx';   // hidden, see Sidebar.jsx

const FEATURE_MAP = {
  'prompt-template':    { component: PromptTemplate,          title: 'Prompt Template' },
  'prompt-decorator':   { component: PromptDecorator,         title: 'Prompt Decorator' },
  'rate-limiting':      { component: RateLimiting,            title: 'AI Rate Limiting' },
  'semantic-cache':     { component: SemanticCaching,         title: 'Semantic Caching' },
  'content-length':     { component: ContentLength,           title: 'Content Length Guardrail' },
  'semantic-guardrail': { component: SemanticPromptGuardrail, title: 'Semantic Prompt Guardrail' },
  'url-guardrail':      { component: UrlGuardrail,            title: 'URL Guardrail' },
  'pii-masking':        { component: PiiMasking,              title: 'PII Masking' },
  'spend-limit':        { component: SpendLimit,              title: 'LLM Spend Limit' },
  'prompt-compression': { component: PromptCompression,       title: 'Prompt Compression' },
  'prompt-injection':   { component: PromptInjection,         title: 'Prompt Injection Guardrail' },
  'azure-content-safety': { component: AzureContentSafety,    title: 'Azure Content Safety' },
  'model-rollout':      { component: ModelRollout,            title: 'Model Weighted Round Robin' },
  // 'time-routing':       { component: TimeRouting,             title: 'Time-Based Model Routing' },
};

export default function App() {
  const [activeTab, setActiveTab] = useState('prompt-decorator');
  const [config, setConfig] = useState(loadConfig);
  const [showSettings, setShowSettings] = useState(!loadConfig().apiKey);

  const handleSave = (newConfig) => {
    saveConfig(newConfig);
    setConfig(newConfig);
  };

  const feature = FEATURE_MAP[activeTab];
  const FeatureComponent = feature?.component;

  const noKey = !config.apiKey;

  return (
    <div style={{
      display: 'flex', height: '100vh', overflow: 'hidden',
      background: 'linear-gradient(135deg, #fdf6f0 0%, #f7f7fb 45%, #f5f6fa 100%)',
    }}>
      <Sidebar activeTab={activeTab} onTabChange={setActiveTab} onSettings={() => setShowSettings(true)} />

      <div style={{ flex: 1, overflowY: 'auto' }}>
        {/* Top bar */}
        <div style={{
          position: 'sticky', top: 0, zIndex: 10,
          background: 'rgba(253,250,247,0.85)', backdropFilter: 'blur(10px)',
          borderBottom: '1px solid #eef0f3',
          padding: '14px 36px',
          display: 'flex', alignItems: 'center', justifyContent: 'space-between',
        }}>
          <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
            <div style={{
              background: '#fff', border: '1px solid #e2e8f0', borderRadius: 10,
              padding: '5px 14px', fontSize: '0.7rem', color: '#94a3b8', fontWeight: 500,
            }}>
              Civica Tax Agency <span style={{ color: '#cbd5e1', margin: '0 4px' }}>/</span>
              <span style={{ color: '#0f172a', fontWeight: 700 }}>{feature?.title}</span>
            </div>
            <span style={{ fontSize: '0.7rem', color: '#94a3b8' }}>
              WSO2 AI Gateway · Civica Tax Agency Demo
            </span>
          </div>
          <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
            {noKey && (
              <div style={{
                background: '#fef9c3', border: '1px solid #fde68a',
                borderRadius: 20, padding: '4px 14px',
                fontSize: '0.75rem', color: '#92400e', fontWeight: 600,
              }}>
                ⚠ No API key configured
              </div>
            )}
            {!noKey && (
              <div style={{
                background: '#dcfce7', border: '1px solid #bbf7d0',
                borderRadius: 20, padding: '4px 14px',
                fontSize: '0.75rem', color: '#166534', fontWeight: 600,
              }}>
                ✓ API key set
              </div>
            )}
            <button
              onClick={() => setShowSettings(true)}
              style={{
                background: '#fff', border: '1px solid #e2e8f0', borderRadius: 8,
                padding: '7px 14px', cursor: 'pointer', fontSize: '0.8rem', color: '#475569',
                fontWeight: 600,
              }}
            >
              ⚙️ Settings
            </button>
            <div style={{
              width: 30, height: 30, borderRadius: '50%',
              background: 'linear-gradient(135deg, #fb923c, #ea580c)',
              display: 'flex', alignItems: 'center', justifyContent: 'center',
              color: '#fff', fontWeight: 700, fontSize: '0.75rem',
              boxShadow: '0 2px 6px rgba(234,88,12,0.3)',
            }}>H</div>
          </div>
        </div>

        {/* Feature content */}
        {FeatureComponent && <FeatureComponent config={config} />}
      </div>

      {showSettings && (
        <SettingsModal config={config} onSave={handleSave} onClose={() => setShowSettings(false)} />
      )}
    </div>
  );
}
