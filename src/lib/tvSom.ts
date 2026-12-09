// Sons da celebração da TV, gerados no navegador (Web Audio). Não usa arquivos de áudio.
// O navegador só libera som depois de um clique ou tecla na página: desbloquearSom() é chamado
// nesses gestos pela TvPage. Antes disso os sons simplesmente não tocam (sem erro).

let contexto: AudioContext | null = null

function obterContexto(): AudioContext | null {
  if (typeof window === 'undefined') return null
  if (!contexto) {
    const AC = window.AudioContext ?? (window as unknown as { webkitAudioContext?: typeof AudioContext }).webkitAudioContext
    if (!AC) return null
    contexto = new AC()
  }
  return contexto
}

// Chamar num clique ou tecla da TV: libera o áudio para o resto da sessão.
export function desbloquearSom(): void {
  const c = obterContexto()
  if (c && c.state === 'suspended') void c.resume().catch(() => {})
}

function ruido(c: AudioContext, segundos: number): AudioBuffer {
  const buffer = c.createBuffer(1, Math.floor(c.sampleRate * segundos), c.sampleRate)
  const dados = buffer.getChannelData(0)
  for (let i = 0; i < dados.length; i++) dados[i] = Math.random() * 2 - 1
  return buffer
}

// Assobio do foguete subindo.
export function somFoguete(): void {
  const c = obterContexto()
  if (!c || c.state !== 'running') return
  const t = c.currentTime
  const osc = c.createOscillator()
  osc.type = 'sine'
  osc.frequency.setValueAtTime(320, t)
  osc.frequency.exponentialRampToValueAtTime(1500, t + 0.6)
  const ganho = c.createGain()
  ganho.gain.setValueAtTime(0.0001, t)
  ganho.gain.exponentialRampToValueAtTime(0.06, t + 0.08)
  ganho.gain.exponentialRampToValueAtTime(0.0001, t + 0.65)
  osc.connect(ganho).connect(c.destination)
  osc.start(t)
  osc.stop(t + 0.7)
}

// Estouro do fogo de artifício: ruído grave que some devagar.
export function somExplosao(volume = 0.45): void {
  const c = obterContexto()
  if (!c || c.state !== 'running') return
  const t = c.currentTime
  const fonte = c.createBufferSource()
  fonte.buffer = ruido(c, 1.4)
  const filtro = c.createBiquadFilter()
  filtro.type = 'lowpass'
  filtro.frequency.setValueAtTime(2200, t)
  filtro.frequency.exponentialRampToValueAtTime(140, t + 1.2)
  const ganho = c.createGain()
  ganho.gain.setValueAtTime(volume, t)
  ganho.gain.exponentialRampToValueAtTime(0.0001, t + 1.3)
  fonte.connect(filtro).connect(ganho).connect(c.destination)
  fonte.start(t)
  fonte.stop(t + 1.4)
}

// Corneta de festa (sobe de tom, curta).
function corneta(c: AudioContext, quando: number, tom: number): void {
  const osc = c.createOscillator()
  osc.type = 'sawtooth'
  osc.frequency.setValueAtTime(tom, quando)
  osc.frequency.linearRampToValueAtTime(tom * 1.5, quando + 0.25)
  const ganho = c.createGain()
  ganho.gain.setValueAtTime(0.0001, quando)
  ganho.gain.exponentialRampToValueAtTime(0.05, quando + 0.03)
  ganho.gain.exponentialRampToValueAtTime(0.0001, quando + 0.35)
  osc.connect(ganho).connect(c.destination)
  osc.start(quando)
  osc.stop(quando + 0.4)
}

// Estourinho de confete (ruído agudo e rápido).
function estouro(c: AudioContext, quando: number): void {
  const fonte = c.createBufferSource()
  fonte.buffer = ruido(c, 0.12)
  const filtro = c.createBiquadFilter()
  filtro.type = 'highpass'
  filtro.frequency.value = 1800
  const ganho = c.createGain()
  ganho.gain.setValueAtTime(0.25, quando)
  ganho.gain.exponentialRampToValueAtTime(0.0001, quando + 0.11)
  fonte.connect(filtro).connect(ganho).connect(c.destination)
  fonte.start(quando)
  fonte.stop(quando + 0.12)
}

// Abertura da festa: cornetas e estourinhos de confete em sequência.
export function somFesta(): void {
  const c = obterContexto()
  if (!c || c.state !== 'running') return
  const t = c.currentTime + 0.05
  const tons = [440, 523, 660, 523, 660, 784]
  tons.forEach((tom, i) => {
    corneta(c, t + i * 0.42, tom)
    estouro(c, t + i * 0.42 + 0.05)
  })
  for (let i = 0; i < 8; i++) estouro(c, t + 2.8 + i * 0.09)
}
