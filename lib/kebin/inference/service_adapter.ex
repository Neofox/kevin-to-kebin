defmodule Kebin.Inference.ServiceAdapter do
  @moduledoc """
  Inference adapter for the local model services used by Kebin.

  ASR goes through the Moonshine-backed HTTP service.
  Translation and summaries use the OpenAI-compatible chat endpoint.
  TTS goes through the Qwen-backed voice cloning service.
  """

  @behaviour Kebin.Inference.Adapter
  require Logger

  alias Kebin.Inference.HttpClient
  alias Kebin.Meetings.Store

  @supported_languages %{
    "en" => "English",
    "ja" => "Japanese",
    "ko" => "Korean",
    "zh" => "Chinese"
  }

  @impl true
  def transcribe_chunk(meeting, payload, meta) do
    if byte_size(payload) < asr_config()[:min_bytes] do
      nil
    else
      Logger.info(
        "ASR request meeting_id=#{meeting.id} bytes=#{byte_size(payload)} duration_ms=#{duration_ms(meta)} mime_type=#{mime_type(meta)} sample_rate=#{meta_value(meta, "sample_rate")} chunk_index=#{meta_value(meta, "chunk_index")} rms=#{meta_value(meta, "rms_level")} peak=#{meta_value(meta, "peak_level")} language=#{meeting_asr_language(meeting)}"
      )

      body =
        HttpClient.post_multipart!(
          asr_config(),
          asr_config()[:path],
          moonshine_request_fields(meeting, payload, meta)
        )

      text =
        body
        |> moonshine_transcription_text!()
        |> blank_to_nil()

      Logger.info(
        "ASR response meeting_id=#{meeting.id} text_len=#{if(text, do: String.length(text), else: 0)} detected_language=#{moonshine_language(body)} preview=#{inspect(truncate_text(text))} debug=#{inspect(moonshine_debug(body))}"
      )

      text
    end
  end

  @impl true
  def translate_segment(text, language) when language in [nil, "", "en"], do: text

  def translate_segment(text, language) do
    prompt = """
    Translate the input into #{language_name(language)}.
    Keep the wording concise and natural.
    Return only the translated text.

    Input:
    #{text}
    """

    llm_json!(
      system_prompt: "You translate meeting transcripts.",
      user_prompt: prompt,
      temperature: 0.1,
      max_tokens: 1000,
      schema: %{
        "name" => "translation_response",
        "strict" => true,
        "schema" => %{
          "type" => "object",
          "properties" => %{
            "translation" => %{"type" => "string"}
          },
          "required" => ["translation"]
        }
      }
    )
    |> Map.get("translation", "")
    |> String.trim()
  end

  @impl true
  def summarize(meeting, segments, language, mode) do
    transcript = summary_transcript(segments)

    prompt = """
    Summarize this meeting transcript in #{language_name(language)}.
    Use the mode "#{mode}" as intent:
    - full: summarize the complete meeting
    - auto-final: final summary after the meeting ended
    - any other value: summarize only the selected range

    Meeting title: #{meeting.title}

    Transcript:
    #{transcript}
    """

    llm_json!(
      system_prompt: "You write meeting summaries for a transcript archive.",
      user_prompt: prompt,
      temperature: 0.2,
      max_tokens: 5_000,
      schema: %{
        "name" => "meeting_summary",
        "strict" => true,
        "schema" => %{
          "type" => "object",
          "properties" => %{
            "title" => %{"type" => "string"},
            "text" => %{"type" => "string"}
          },
          "required" => ["title", "text"]
        }
      }
    )
    |> normalize_summary(language, mode)
  end

  @impl true
  def summarize_many(meeting, segments, languages, mode) do
    transcript = summary_transcript(segments)
    requested_languages = Enum.uniq(languages)
    language_list = Enum.map_join(requested_languages, ", ", &language_name/1)

    llm_json!(
      system_prompt: "You write meeting summaries for a transcript archive.",
      user_prompt: """
      Summarize this meeting transcript in these languages: #{language_list}.
      You must return exactly one summary entry for each requested language.
      Do not omit any requested language.
      Use the mode "#{mode}" as intent:
      - full: summarize the complete meeting
      - auto-final: final summary after the meeting ended
      - any other value: summarize only the selected range

      Meeting title: #{meeting.title}

      Transcript:
      #{transcript}
      """,
      temperature: 0.2,
      max_tokens: 10_000,
      schema: %{
        "name" => "meeting_summaries",
        "strict" => true,
        "schema" => %{
          "type" => "object",
          "properties" => %{
            "summaries" => %{
              "type" => "array",
              "items" => %{
                "type" => "object",
                "properties" => %{
                  "language" => %{"type" => "string", "enum" => requested_languages},
                  "title" => %{"type" => "string"},
                  "text" => %{"type" => "string"}
                },
                "required" => ["language", "title", "text"]
              }
            }
          },
          "required" => ["summaries"]
        }
      }
    )
    |> normalize_summaries(requested_languages, mode)
    |> ensure_requested_summaries(meeting, segments, requested_languages, mode)
  end

  @impl true
  def synthesize(text, voice_profile) do
    reference_path = voice_profile_path(voice_profile)
    audio_binary = File.read!(reference_path)

    body =
      HttpClient.post_multipart!(tts_config(), tts_config()[:path], [
        multipart_field(
          "reference_audio",
          audio_binary,
          voice_profile.original_file_name,
          mime_type(reference_path)
        ),
        {"reference_text", voice_profile.reference_text || ""},
        {"text", text},
        {"language", tts_language(text)}
      ])

    output_binary =
      body
      |> Map.get("audio_base64")
      |> case do
        nil -> raise "tts service response missing audio_base64"
        encoded -> Base.decode64!(encoded)
      end

    extension = Map.get(body, "audio_extension", ".wav")
    file_name = "tts-#{System.system_time(:millisecond)}#{normalize_extension(extension)}"
    audio_url = Store.write_generated_audio(file_name, output_binary)

    %{
      audio_url: audio_url,
      duration_ms: Map.get(body, "duration_ms", estimated_duration_ms(text))
    }
  end

  defp llm_json!(opts) do
    body = llm_response_body!(opts)

    case llm_response_json(body) do
      nil ->
        raise "llm response missing structured JSON payload: #{inspect(truncate_body(body))}"

      payload ->
        payload
    end
  end

  defp llm_response_body!(opts) do
    request = %{
      model: llm_config()[:model],
      messages: [
        %{role: "system", content: opts[:system_prompt]},
        %{role: "user", content: opts[:user_prompt]}
      ],
      extra_body: %{
        "chat_template_kwargs" => %{
          "enable_thinking" => false
        }
      },
      temperature: opts[:temperature] || 0.2,
      max_tokens: opts[:max_tokens] || 9000
    }

    HttpClient.post_json!(
      llm_config(),
      llm_config()[:path],
      maybe_put_response_format(request, opts[:schema])
    )
  end

  defp normalize_summary(payload, language, mode) do
    title =
      payload
      |> Map.get("title")
      |> blank_to_nil()
      |> case do
        nil -> default_summary_title(language, mode)
        value -> value
      end

    text =
      payload
      |> Map.get("text", "")
      |> String.trim()

    %{title: title, text: text}
  end

  defp normalize_summaries(payload, requested_languages, mode) do
    payload
    |> Map.get("summaries", [])
    |> Enum.reduce(%{}, fn summary, acc ->
      language = Map.get(summary, "language")

      if language in requested_languages do
        Map.put(acc, language, %{
          language: language,
          title:
            summary
            |> Map.get("title")
            |> blank_to_nil()
            |> case do
              nil -> default_summary_title(language, mode)
              value -> value
            end,
          text: Map.get(summary, "text", "") |> String.trim()
        })
      else
        acc
      end
    end)
    |> then(fn by_language ->
      Enum.map(requested_languages, fn language ->
        Map.get(by_language, language, %{
          language: language,
          title: default_summary_title(language, mode),
          text: ""
        })
      end)
    end)
  end

  defp ensure_requested_summaries(summaries, meeting, segments, requested_languages, mode) do
    summaries_by_language = Map.new(summaries, &{&1.language, &1})

    Enum.map(requested_languages, fn language ->
      case Map.get(summaries_by_language, language) do
        %{text: text} = summary when text not in [nil, ""] ->
          summary

        _missing ->
          Logger.warning(
            "summary batch missing language=#{language} for meeting_id=#{meeting.id}; falling back to single-language retry"
          )

          summarize(meeting, segments, language, mode)
          |> Map.put(:language, language)
      end
    end)
  end

  defp summary_transcript([]), do: "(no transcript available)"

  defp summary_transcript(segments) do
    Enum.map_join(segments, "\n", fn segment ->
      "[#{segment.sequence}] #{segment.text}"
    end)
  end

  defp moonshine_request_fields(meeting, payload, meta) do
    [
      multipart_field("audio", payload, audio_file_name(meta), mime_type(meta)),
      {"meeting_id", meeting.id},
      {"duration_ms", to_string(duration_ms(meta))}
    ]
    |> maybe_put_form_field("language", meeting_asr_language(meeting))
  end

  defp moonshine_transcription_text!(%{"text" => text}) when is_binary(text), do: text

  defp moonshine_transcription_text!(body) do
    raise "moonshine response missing text: #{inspect(truncate_body(body))}"
  end

  defp moonshine_language(%{"language" => language}) when is_binary(language), do: language
  defp moonshine_language(_body), do: nil

  defp moonshine_debug(%{"debug" => debug}) when is_map(debug), do: debug
  defp moonshine_debug(_body), do: nil

  defp duration_ms(meta) do
    meta["duration_ms"] || meta[:duration_ms] || 0
  end

  defp meta_value(meta, key) when is_map(meta) do
    case key do
      "chunk_index" -> meta["chunk_index"] || meta[:chunk_index]
      "peak_level" -> meta["peak_level"] || meta[:peak_level]
      "rms_level" -> meta["rms_level"] || meta[:rms_level]
      "sample_rate" -> meta["sample_rate"] || meta[:sample_rate]
      _other -> nil
    end
  end

  defp audio_file_name(meta) do
    extension =
      meta
      |> mime_type()
      |> extension_from_mime()

    "chunk#{extension}"
  end

  defp mime_type(meta) when is_map(meta) do
    meta
    |> then(fn data -> data["mime_type"] || data[:mime_type] || "audio/webm" end)
    |> String.split(";", parts: 2)
    |> List.first()
  end

  defp mime_type(path) when is_binary(path) do
    case Path.extname(path) do
      ".m4a" -> "audio/mp4"
      ".mp3" -> "audio/mpeg"
      ".wav" -> "audio/wav"
      ".webm" -> "audio/webm"
      _other -> "application/octet-stream"
    end
  end

  defp extension_from_mime("audio/mp4"), do: ".m4a"
  defp extension_from_mime("audio/mpeg"), do: ".mp3"
  defp extension_from_mime("audio/wav"), do: ".wav"
  defp extension_from_mime("audio/webm"), do: ".webm"
  defp extension_from_mime(_mime), do: ".bin"

  defp multipart_field(name, binary, file_name, content_type) do
    {name, {binary, filename: file_name, content_type: content_type}}
  end

  defp normalize_extension("." <> _rest = extension), do: extension
  defp normalize_extension(extension), do: ".#{extension}"

  defp estimated_duration_ms(text), do: max(String.length(text) * 55, 1_500)

  defp blank_to_nil(nil), do: nil
  defp blank_to_nil(""), do: nil
  defp blank_to_nil(text), do: if(String.trim(text) == "", do: nil, else: String.trim(text))

  defp maybe_put_response_format(request, nil), do: request

  defp maybe_put_response_format(request, schema) do
    Map.put(request, :response_format, %{
      type: "json_schema",
      json_schema: schema
    })
  end

  defp maybe_put_form_field(fields, _key, nil), do: fields
  defp maybe_put_form_field(fields, _key, ""), do: fields
  defp maybe_put_form_field(fields, key, value), do: fields ++ [{key, value}]

  defp sanitize_llm_output(content) do
    content
    |> strip_think_tags()
    |> strip_thinking_process()
    |> String.trim()
  end

  defp decode_json_output!(content) do
    case Jason.decode(content) do
      {:ok, decoded} ->
        decoded

      {:error, _reason} ->
        content
        |> extract_json_object!()
        |> Jason.decode!()
    end
  end

  defp extract_json_object!(content) do
    case Regex.run(~r/\{.*\}/s, content) do
      [json] -> json
      _other -> raise "llm response was not valid JSON: #{inspect(content)}"
    end
  end

  defp llm_response_json(%{} = body) do
    case llm_message_parsed(body) do
      %{} = parsed ->
        parsed

      _other ->
        case llm_response_content(body) do
          content when is_binary(content) -> decode_json_output!(sanitize_llm_output(content))
          _other -> nil
        end
    end
  end

  defp llm_response_json(body) when is_binary(body),
    do: decode_json_output!(sanitize_llm_output(body))

  defp llm_response_json(_body), do: nil

  defp llm_response_content(%{} = body) do
    case llm_choice_message(body) do
      %{"content" => content} when is_binary(content) ->
        content

      %{"content" => content} when is_list(content) ->
        Enum.map_join(content, "", &content_part_text/1)

      _other ->
        llm_choice_text(body) ||
          llm_response_output_text(body) ||
          llm_error_message(body)
    end
  end

  defp llm_response_content(body) when is_binary(body), do: body
  defp llm_response_content(_body), do: nil

  defp llm_choice_message(%{"choices" => [choice | _rest]}) when is_map(choice) do
    case choice do
      %{"message" => %{} = message} -> message
      _other -> nil
    end
  end

  defp llm_choice_message(_body), do: nil

  defp llm_message_parsed(body) do
    case llm_choice_message(body) do
      %{"parsed" => %{} = parsed} ->
        parsed

      %{"content" => content} when is_list(content) ->
        Enum.find_value(content, fn
          %{"type" => "json_schema", "json" => %{} = parsed} -> parsed
          %{"parsed" => %{} = parsed} -> parsed
          _other -> nil
        end)

      _other ->
        nil
    end
  end

  defp llm_choice_text(%{"choices" => [choice | _rest]}) when is_map(choice) do
    case choice do
      %{"text" => text} when is_binary(text) -> text
      _other -> nil
    end
  end

  defp llm_choice_text(_body), do: nil

  defp llm_response_output_text(%{"response" => %{"output_text" => text}})
       when is_binary(text),
       do: text

  defp llm_response_output_text(_body), do: nil

  defp llm_error_message(%{"error" => %{"message" => message}}) when is_binary(message),
    do: message

  defp llm_error_message(_body), do: nil

  defp content_part_text(%{"text" => text}) when is_binary(text), do: text

  defp content_part_text(%{"type" => "output_text", "text" => text}) when is_binary(text),
    do: text

  defp content_part_text(other), do: inspect(other)

  defp truncate_body(body) do
    body
    |> inspect(limit: 20, printable_limit: 500)
  end

  defp truncate_text(text, max_length \\ 80)

  defp truncate_text(nil, _max_length), do: nil

  defp truncate_text(text, max_length) when is_binary(text) and byte_size(text) > max_length do
    String.slice(text, 0, max_length) <> "..."
  end

  defp truncate_text(text, _max_length), do: text

  defp strip_think_tags(content) do
    Regex.replace(~r/<think>.*?<\/think>/su, content, "")
  end

  defp strip_thinking_process(content) do
    case Regex.split(~r/\bThinking Process:\b/iu, content, parts: 2) do
      [head, _tail] -> head
      [single] -> single
    end
  end

  defp voice_profile_path(voice_profile) do
    Application.fetch_env!(:kebin, :voice_upload_dir)
    |> Path.join(voice_profile.stored_file_name)
  end

  defp language_name(language), do: Map.get(@supported_languages, language, language)

  defp meeting_asr_language(meeting) do
    meeting[:asr_language] || asr_config()[:language]
  end

  defp tts_language(text) do
    cond do
      String.match?(text, ~r/\p{Hangul}/u) -> "Korean"
      String.match?(text, ~r/\p{Han}/u) -> "Chinese"
      String.match?(text, ~r/\p{Hiragana}|\p{Katakana}/u) -> "Japanese"
      true -> "English"
    end
  end

  defp default_summary_title("ko", "auto-final"), do: "최종 한국어 요약"
  defp default_summary_title("ko", "full"), do: "전체 회의 한국어 요약"
  defp default_summary_title("ko", _mode), do: "선택 구간 한국어 요약"
  defp default_summary_title(_language, "auto-final"), do: "Final Meeting Summary"
  defp default_summary_title(_language, "full"), do: "Full Meeting Summary"
  defp default_summary_title(_language, _mode), do: "Selected Range Summary"

  defp llm_config, do: config!(:llm)
  defp asr_config, do: config!(:asr)
  defp tts_config, do: config!(:tts)

  defp config!(key) do
    :kebin
    |> Application.fetch_env!(:inference_services)
    |> Keyword.fetch!(key)
  end
end
