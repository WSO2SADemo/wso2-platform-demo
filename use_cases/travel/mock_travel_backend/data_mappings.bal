// Mock flight database — keyed by flightId
map<Flight> flightDatabase = {
    "FL-001": {
        flightId: "FL-001",
        airline: "SkyWays",
        origin: "NYC",
        destination: "LON",
        departureDate: "2026-10-01",
        departureTime: "08:00",
        arrivalTime: "20:00",
        price: 650.00,
        availableSeats: 12
    },
    "FL-002": {
        flightId: "FL-002",
        airline: "OceanicAir",
        origin: "NYC",
        destination: "LON",
        departureDate: "2026-10-01",
        departureTime: "14:30",
        arrivalTime: "02:30",
        price: 480.00,
        availableSeats: 5
    },
    "FL-003": {
        flightId: "FL-003",
        airline: "SkyWays",
        origin: "LON",
        destination: "PAR",
        departureDate: "2026-10-05",
        departureTime: "09:15",
        arrivalTime: "11:00",
        price: 150.00,
        availableSeats: 20
    },
    "FL-004": {
        flightId: "FL-004",
        airline: "EuroJet",
        origin: "NYC",
        destination: "PAR",
        departureDate: "2026-10-01",
        departureTime: "22:00",
        arrivalTime: "11:15",
        price: 720.00,
        availableSeats: 3
    }
};

// Mock hotel database — keyed by hotelId
map<Hotel> hotelDatabase = {
    "HT-001": {
        hotelId: "HT-001",
        name: "The Grand London",
        city: "LON",
        pricePerNight: 220.00,
        rating: 4.5,
        availableRooms: 8
    },
    "HT-002": {
        hotelId: "HT-002",
        name: "Riverside Inn London",
        city: "LON",
        pricePerNight: 130.00,
        rating: 3.8,
        availableRooms: 15
    },
    "HT-003": {
        hotelId: "HT-003",
        name: "Hotel Le Marais",
        city: "PAR",
        pricePerNight: 190.00,
        rating: 4.3,
        availableRooms: 6
    },
    "HT-004": {
        hotelId: "HT-004",
        name: "Central Paris Suites",
        city: "PAR",
        pricePerNight: 275.00,
        rating: 4.7,
        availableRooms: 4
    }
};

// Mock booking database — keyed by bookingId
map<Booking> bookingDatabase = {};

int bookingCounter = 100;
