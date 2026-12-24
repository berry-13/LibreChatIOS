import Foundation

/// LibreChat persists many failures as a typed JSON payload
/// (`{"type":"tool_call_truncated"}`) that the web renders as a sentence.
/// This gives the same sentence for the codes the web knows; anything else,
/// including a provider's own prose, is left as written.
public enum ServerErrorCopy {
    public static func text(_ raw: String) -> String {
        sentence(for: raw)?.message ?? raw
    }

    public static func sentence(for raw: String) -> (code: String, message: String)? {
        guard raw.utf8.count <= 65_536,
              let start = raw.firstIndex(of: "{"), let end = raw.lastIndex(of: "}"), start < end,
              let data = String(raw[start...end]).data(using: .utf8),
              let body = (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue else {
            return nil
        }
        // OpenAI-style bodies nest the code under `error`.
        let named = body["code"]?.stringValue ?? body["type"]?.stringValue
        let payload = named == nil ? body["error"]?.objectValue ?? body : body
        guard let code = named ?? payload["code"]?.stringValue ?? payload["type"]?.stringValue,
              let message = message(code, payload) else { return nil }
        return (code, message)
    }

    private static func message(_ code: String, _ payload: [String: JSONValue]) -> String? {
        switch code {
        case "concurrent":
            if let limit = payload["limit"]?.intValue, limit > 1 {
                return "Only \(limit) messages can run at once. Wait for the other responses to finish."
            }
            return "Only one message can run at a time. Wait for the current response to finish."
        case "message_limit", "tool_call_limit", "file_upload_limit", "tts_limit", "stt_limit":
            return "You have reached a request limit. Wait a moment and try again."
        case "INPUT_LENGTH":
            return "Your message is too long for this conversation's context window. "
                + "Shorten it, raise the max context size, or start a new chat."
        case "token_balance":
            return "You do not have enough balance left for this request."
        case "expired_user_key":
            return "Your API key expired. Update it in Settings."
        case "no_user_key": return "Add your own API key in Settings to send messages."
        case "invalid_user_key": return "The API key you saved could not be read. Update it and try again."
        case "no_base_url": return "Add your API URL in Settings to send messages."
        case "invalid_base_url":
            return "The saved API URL cannot be used. Update it to a valid external HTTP or HTTPS address."
        default: return fixed[code]
        }
    }

    private static let fixed: [String: String] = [
        "a2a_answer_revised": "The remote agent changed its answer after it was shown.",
        "a2a_files_unsupported": "The remote agent does not accept these files. Remove the attachments and resend the message.",
        "a2a_history_unsupported": "The remote agent cannot see the earlier messages of this request. Send a single message.",
        "a2a_question_unsupported": "The remote agent asked a question that cannot be answered here, so the task was canceled.",
        "a2a_rejected": "The remote agent refused the task or canceled it.",
        "a2a_task_failed": "The remote agent could not complete the task.",
        "a2a_too_large": "The message or the answer is too large for this remote agent.",
        "a2a_unavailable": "The remote agent could not be reached or stopped answering. Try again later.",
        "agent_access": "You do not have access to this agent.",
        "agent_not_found": "This agent is no longer available.",
        "assistant_output_blocked": "Blocked by reply privacy checks. Only the approved text is shown.",
        "assistant_output_unsupported": "Assistant reply protection requires a new text-only turn in Agent chat. Send a new message without attachments.",
        "assistant_output_withheld": "The reply was withheld because it could not pass privacy checks. Try rephrasing your request.",
        "auth_failed": "Your session could not be verified. Sign in again, then resend the message.",
        "ban": "Your account is temporarily banned for violating the terms of service.",
        "code_environment_refused": "This agent's code environment is not available. Contact your administrator.",
        "code_interpreter_spreadsheet_unavailable": "An attached spreadsheet has no extracted text. Enable Run Code, or reattach it with Run Code off.",
        "compaction_failed": "Could not compact the context: the summarizer produced no summary. Nothing was changed.",
        "content_filter_block": "This message was blocked by a content filter, so it was not sent.",
        "document_page_limit": "The attached PDFs have more pages than one request can carry. Send fewer or shorter PDFs.",
        "endpoint_address_blocked": "This endpoint is not available. Contact your administrator.",
        "google_tool_conflict": "Built-in Google tools cannot be used together with external tools. Disable one of the two and try again.",
        "insufficient_quota": "The API key in use has no quota left.",
        "invalid_api_key": "The API key in use was rejected.",
        "invalid_request_error": "The provider rejected this request as invalid. Check the model and parameters, then try again.",
        "model_no_answer": "The model stopped without writing an answer. Try again, or rephrase your message.",
        "model_stream_closed": "The model provider closed the connection before the response finished. Try again.",
        "model_stream_stalled": "The model provider stopped sending the response, and the request timed out. Try again.",
        "model_tool_call_failed": "The model stopped because it could not make a valid tool call. Try again, or rephrase your message.",
        "moderation": "This message was flagged by the moderation system, so it was not sent. Edit the message or start a new chat.",
        "no_system_messages": "This model does not accept custom instructions. Remove them, or pick a model that supports them.",
        "output_budget_exhausted": "The model used its whole output budget on reasoning. Lower the thinking level or raise the max output tokens.",
        "refusal": "The model declined to answer this request. Rewrite your message and try again.",
        "resource_recovery_required": "Some files from this conversation could not be restored. Reattach them and try again.",
        "sdk_runtime_composition_unsupported": "What this agent runs on cannot work with other agents. Remove its subagents and handoffs.",
        "sdk_runtime_forbidden": "You do not have access to what this agent runs on. Ask an administrator, or use another agent.",
        "sdk_runtime_invalid": "What this agent runs on is not set up correctly. Ask an administrator to check it.",
        "sdk_runtime_tools_unsupported": "This agent runs on a remote agent, which cannot use tools from here.",
        "sdk_runtime_unavailable": "What this agent runs on is not available on this server.",
        "session_run_budget_exhausted": "This session run reached its spend ceiling.",
        "session_run_budget_unavailable": "Spend protection is unavailable for this session run.",
        "stateful_code_environment_not_allowed": "This server does not allow the persistent code environment this agent requested.",
        "stream_expired": "The response stream has expired or already completed. Please try again.",
        "subscription_run_refused": "This run was not carried out. Check the subscription in the agent's Events section.",
        "terms_not_accepted": "Accept the terms and conditions to continue, then resend the message.",
        "tool_call_truncated": "The model reached its output token limit before finishing a tool call. Raise the max output tokens or ask for less.",
        "tool_output_unsupported": "Tool output protection requires a new text-only Agent chat with only the calculator enabled.",
        "tool_output_withheld": "The tool result was withheld because it could not pass privacy checks."
    ]
}
