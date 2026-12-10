from pydantic_settings import BaseSettings

class Settings(BaseSettings):
    PROJECT_NAME: str = "Computer Acquisition System"

   #Wait until database finishes

    DATABASE_URL: str = "postgresql://postgres:123456@localhost:5432/computer_acquisition_db"

    class Config:
        env_file = ".env"

settings = Settings()