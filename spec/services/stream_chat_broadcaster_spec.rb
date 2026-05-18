require "rails_helper"

RSpec.describe StreamChatBroadcaster do
  let(:conversation) { create(:conversation, model_id: "llama-3.3-70b-versatile", provider: "groq") }
  let(:sse) { double("SSE", write: nil) }

  subject(:broadcaster) { described_class.new(sse, conversation: conversation) }

  describe "#stream_chunk (calcula deltas, no manda buffer acumulado)" do
    it "emite SOLO el delta entre la llamada anterior y la actual" do
      broadcaster.show_streaming_placeholder

      broadcaster.stream_chunk("Hola")
      broadcaster.stream_chunk("Hola mund")
      broadcaster.stream_chunk("Hola mundo")

      expect(sse).to have_received(:write).with({ chunk: "Hola" }.to_json).ordered
      expect(sse).to have_received(:write).with({ chunk: " mund" }.to_json).ordered
      expect(sse).to have_received(:write).with({ chunk: "o" }.to_json).ordered
    end

    it "suprime el streaming cuando el AI emite JSON de tool call" do
      broadcaster.show_streaming_placeholder

      # AI streamea el JSON de un create_reminder — el CLI no puede
      # re-renderizar lo ya impreso, así que mejor esperar al final.
      broadcaster.stream_chunk(%({))
      broadcaster.stream_chunk(%({"tool":"create_reminder"))
      broadcaster.stream_chunk(%({"tool":"create_reminder","scheduled_for":"..."}))

      expect(sse).not_to have_received(:write)
    end

    it "no emite delta vacío si la llamada repite el mismo buffer" do
      broadcaster.show_streaming_placeholder
      broadcaster.stream_chunk("Hola")
      broadcaster.stream_chunk("Hola")
      expect(sse).to have_received(:write).once
    end

    # Regresión: ProcessUserMessage acumula en un solo String que muta con
    # `<<` y pasa la MISMA referencia a stream_chunk en cada token. Si
    # guardamos @last_sent = @buffer, ambos quedan apuntando al mismo objeto
    # y la siguiente mutación de PUM "actualiza" también @last_sent — el
    # delta queda permanentemente vacío y sólo llega el primer chunk al CLI.
    it "calcula delta correctamente cuando recibe la MISMA referencia de String mutada" do
      broadcaster.show_streaming_placeholder

      pum_buffer = +""
      [ "¡", "Claro", "! ", "Estoy", " aquí." ].each do |delta|
        pum_buffer << delta
        broadcaster.stream_chunk(pum_buffer)
      end

      expect(sse).to have_received(:write).with({ chunk: "¡" }.to_json).ordered
      expect(sse).to have_received(:write).with({ chunk: "Claro" }.to_json).ordered
      expect(sse).to have_received(:write).with({ chunk: "! " }.to_json).ordered
      expect(sse).to have_received(:write).with({ chunk: "Estoy" }.to_json).ordered
      expect(sse).to have_received(:write).with({ chunk: " aquí." }.to_json).ordered
    end
  end

  describe "#replace_streaming_placeholder" do
    it "manda el contenido final como chunk único cuando nunca se streameó (tool case)" do
      broadcaster.show_streaming_placeholder
      broadcaster.stream_chunk(%({"tool":"create_reminder","message":"x"})) # suprimido

      msg = double("Message", content: "⏰ Recordatorio #5 programado", model_id: "m", provider: "groq")
      broadcaster.replace_streaming_placeholder(msg)

      # 2 writes: chunk con el contenido + done (que también incluye content).
      expect(sse).to have_received(:write).with({ chunk: "⏰ Recordatorio #5 programado" }.to_json)
      expect(sse).to have_received(:write).with(/"done":true/)
    end

    it "emite `replace` cuando ya streameamos y el final difiere (tool override)" do
      broadcaster.show_streaming_placeholder
      broadcaster.stream_chunk("Voy a recordarte...")

      msg = double("Message", content: "⏰ Recordatorio #5 programado", model_id: "m", provider: "groq")
      broadcaster.replace_streaming_placeholder(msg)

      expect(sse).to have_received(:write).with(/"replace":"⏰ Recordatorio #5 programado"/)
    end

    it "no manda chunk extra si el final es igual al stream acumulado" do
      broadcaster.show_streaming_placeholder
      broadcaster.stream_chunk("Hola mundo")

      msg = double("Message", content: "Hola mundo", model_id: "m", provider: "groq")
      broadcaster.replace_streaming_placeholder(msg)

      # Solo el chunk del stream + el done; sin replace.
      expect(sse).to have_received(:write).with({ chunk: "Hola mundo" }.to_json)
      expect(sse).to have_received(:write).with(/"done":true/)
      expect(sse).not_to have_received(:write).with(/"replace"/)
    end
  end

  describe "#append_message (replies determinísticos sin AI)" do
    let(:assistant_msg) { create(:message, conversation: conversation, role: "assistant", content: "Son las 09:02") }

    it "emite chunk + done con provider=rails para assistant messages" do
      broadcaster.append_message(assistant_msg)
      expect(sse).to have_received(:write).with(/"chunk":"Son las 09:02"/)
      expect(sse).to have_received(:write).with(/"provider":"rails"/)
    end

    it "ignora user messages (el user ya los tipeó en su CLI)" do
      user_msg = create(:message, conversation: conversation, role: "user", content: "hola")
      broadcaster.append_message(user_msg)
      expect(sse).not_to have_received(:write)
    end
  end
end
