# Mikhael — Personal AI Assistant
# Copyright (C) 2026 Nicolás S. Navarro
# Licensed under AGPL-3.0 — https://www.gnu.org/licenses/agpl-3.0.html
require_relative "openai_compatible_client"

module Ai
  # Hasta v3.0 Groq compartía cliente con Ollama vía RubyLLM (slot :openai).
  # v3.1 lo migra a su propia subclass de OpenAiCompatibleClient para:
  #   - Exponer `tools:` al modelo (RubyLLM v1.15 no lo expone).
  #   - Tener control total sobre el shape de request/response.
  #   - Eliminar acoplamiento con la versión del gem.
  # Ollama queda solo en RubyLlmClient hasta que el gem soporte tools o lo
  # migremos también a OpenAi-compatible path (Ollama tiene endpoint compatible).
  #
  # Groq usa los model_ids sin prefijo "groq/" (ej. "llama-3.3-70b-versatile").
  # `model_prefix` igual lo dejamos vacío via no-op del strip — los model_ids
  # del registry para Groq ya vienen sin prefijo.
  class GroqClient < OpenAiCompatibleClient
    def self.api_base    = "https://api.groq.com/openai/v1"
    def self.model_prefix = "groq"  # no aplica en la práctica; los IDs no llevan prefix

    def api_key      = ENV.fetch("GROQ_API_KEY", "")
    def provider_name = "groq"
  end
end
