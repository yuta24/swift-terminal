import Foundation

extension ModState {
  public struct ProgramStatus: Equatable, Sendable {
    public struct Record: Equatable, Sendable {
      public let id: String
      public let state: String
      public let kind: String?
      public let progress: Int?
      public let app: String?
      public let title: String?
      public let message: String?

      public init(id: String, state: String, kind: String? = nil, progress: Int? = nil,
                  app: String? = nil, title: String? = nil, message: String? = nil) {
        self.id = id
        self.state = state
        self.kind = kind
        self.progress = progress
        self.app = app
        self.title = title
        self.message = message
      }
    }

    public let root: Record?
    public let records: [Record]

    public init(root: Record?, records: [Record]) {
      self.root = root
      self.records = records
    }

    var json: [String: Any] {
      var status = Self.fields(root)
      status["records"] = records.map { record in
        var fields = Self.fields(record)
        fields["id"] = record.id
        return fields
      }
      return status
    }

    private static func fields(_ record: Record?) -> [String: Any] {
      [
        "state": record?.state as Any? ?? NSNull(),
        "kind": record?.kind as Any? ?? NSNull(),
        "progress": record?.progress as Any? ?? NSNull(),
        "app": record?.app as Any? ?? NSNull(),
        "title": record?.title as Any? ?? NSNull(),
        "message": record?.message as Any? ?? NSNull()
      ]
    }
  }
}
