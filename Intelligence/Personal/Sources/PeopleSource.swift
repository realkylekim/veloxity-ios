import Contacts
import Foundation

struct ContactSource:PersonalProvider {
    let source = PersonalSource.contacts
    func grant() async -> PersonalGrant {
        switch CNContactStore.authorizationStatus(for:.contacts) {
        case .authorized: .granted
        case .limited: .limited
        case .notDetermined: .notAsked
        default: .refused
        }
    }
    func ask() async -> PersonalGrant { _ = try? await CNContactStore().requestAccess(for:.contacts); return await grant() }

    struct Person:Sendable {
        var id:String, name:String, nickname:String, company:String, phones:[String], mails:[String], relations:[String], dates:[(name:String,date:DateComponents)], address:String
        /// The next time a date comes round.
        func next(_ part:DateComponents,after now:Date = Date()) -> Date? {
            var day = DateComponents(); day.month = part.month; day.day = part.day
            let calendar = Calendar.current, today = calendar.startOfDay(for:now)
            return calendar.nextDate(after:today.addingTimeInterval(-1),matching:day,matchingPolicy:.previousTimePreservingSmallerComponents)
        }
    }
    func people(matching name:String? = nil) async throws -> [Person] {
        guard await grant().usable else { throw AgentProblem.closed("contacts") }
        return try await Task.detached(priority:.userInitiated) {
            let store = CNContactStore(), request = CNContactFetchRequest(keysToFetch:[CNContactIdentifierKey,CNContactNicknameKey,CNContactOrganizationNameKey,CNContactPhoneNumbersKey,CNContactEmailAddressesKey,
                CNContactRelationsKey,CNContactBirthdayKey,CNContactDatesKey,CNContactPostalAddressesKey].map { $0 as CNKeyDescriptor } + [CNContactFormatter.descriptorForRequiredKeys(for:.fullName)])
            request.predicate = name.map(CNContact.predicateForContacts(matchingName:))
            var found:[Person] = []
            try store.enumerateContacts(with:request) { contact,stop in
                var dates = contact.dates.map { (name:CNLabeledValue<NSDateComponents>.localizedString(forLabel:$0.label ?? ""),date:$0.value as DateComponents) }
                if let birthday = contact.birthday { dates.insert(("birthday",birthday),at:0) }
                found.append(Person(id:contact.identifier,name:CNContactFormatter.string(from:contact,style:.fullName) ?? contact.organizationName,nickname:contact.nickname,company:contact.organizationName,
                    phones:contact.phoneNumbers.map(\.value.stringValue),mails:contact.emailAddresses.map { $0.value as String },
                    relations:contact.contactRelations.map { CNLabeledValue<CNContactRelation>.localizedString(forLabel:$0.label ?? "") + ": " + $0.value.name },dates:dates,
                    address:contact.postalAddresses.first.map { CNPostalAddressFormatter.string(from:$0.value,style:.mailingAddress).replacingOccurrences(of:"\n",with:", ") } ?? ""))
                if found.count >= 5000 { stop.pointee = true }
            }
            return found.filter { !$0.name.isEmpty }
        }.value
    }
    func facts() async throws -> [PersonalFact] {
        try await people().map { person in
            // Numbers and addresses are looked up when needed, not indexed.
            var fact = PersonalFact(id:"person-" + person.id,kind:.person,title:person.name,detail:([person.nickname,person.company] + person.relations).filter { !$0.isEmpty }.joined(separator:", "),source:.contacts)
            fact.ref = person.id
            fact.tags = person.dates.map(\.name)
            return fact
        }
    }
}
