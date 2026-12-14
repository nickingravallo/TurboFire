const send = body => window.webkit.messageHandlers.solver.postMessage(body)
let current
let nextID = 1

window.releaseSolver = () => {
  if (!current) return
  const job = current
  current = null
  job.wake?.()
  return send({ clear: true })
}

window.exportRange = (player, range) => {
  const rows = Object.entries(range).map(([hand, weight]) => hand + ',' + weight)
  window.webkit.messageHandlers.saveRange.postMessage({ player, csv: ['hand,weight', ...rows].join('\n') })
}

async function train(job, emit) {
  const { request } = job
  emit({ session: job.id })
  if (!job.iteration) await send(request)
  while (current === job) {
    if (job.paused) await new Promise(resolve => { job.wake = resolve })
    if (current !== job) break
    if (!job.finish || !job.iteration) {
      const usage = await send({ step: true })
      if (current !== job) break
      job.iteration++
      emit({ ...usage, iteration: job.iteration, status: 'training' })
    }
    const iteration = job.iteration
    const limit = iteration >= request.iterations
    if (!job.finish && iteration !== 1 && iteration % request.exploitabilityCheckInterval && !limit) continue
    const exploitability = await send({ check: true })
    if (current !== job) break
    const reached = exploitability <= request.target
    const status = job.finish ? 'stopped' : reached ? 'target' : limit ? 'limit' : 'training'
    emit({ iteration, exploitability, status, resumable: job.finish && !reached && !limit })
    if (status !== 'training') return
  }
  emit({ status: 'cancelled' })
}

window.solverRequest = async (url, options) => {
  const route = url.split('/').pop()
  const request = JSON.parse(options.body)
  if (route === 'train') current = { request, id: nextID++, iteration: 0 }
  else if (!current || current.id !== request.session) throw new Error('Solver unavailable.')
  const job = current
  if (route === 'node') return new Response(await send({ path: request.path }))
  if (route === 'cancel') {
    await window.releaseSolver()
    return new Response(null, { status: 204 })
  }
  job.paused = route === 'pause'
  job.finish = route === 'stop'
  if (route !== 'train' && route !== 'continue') {
    if (!job.paused) job.wake?.()
    return Response.json({ paused: job.paused })
  }
  return new Response(new ReadableStream({
    async start(controller) {
      const encoder = new TextEncoder()
      const emit = update => controller.enqueue(encoder.encode(JSON.stringify(update) + '\n'))
      try {
        await train(job, emit)
      } catch (error) {
        emit({ error: error.message })
      }
      controller.close()
    },
  }))
}
